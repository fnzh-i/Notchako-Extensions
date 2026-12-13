import CryptoKit
import Foundation
import Testing
@testable import NotchWhoEngine

/// In-memory keys and a temp directory: never touches the real Keychain or shows a prompt.
@Suite(.serialized) struct VaultTests {
    private final class MemoryKeyStore: VaultKeyStoring {
        var keys: [UUID: SymmetricKey] = [:]
        func key(for id: UUID) throws -> SymmetricKey? { keys[id] }
        func store(_ key: SymmetricKey, for id: UUID) throws { keys[id] = key }
        func removeAll(except kept: UUID?) throws { keys = keys.filter { $0.key == kept } }
    }

    private final class FakeAuthenticator {
        var reasons: [String] = []
        var failure: Error?
        func callAsFunction(_ reason: String) async throws {
            reasons.append(reason)
            if let failure { throw failure }
        }
    }

    private struct Denied: Error {}

    private let directory: URL
    private let keys = MemoryKeyStore()
    private let auth = FakeAuthenticator()
    private let vault: BiometricVault

    init() {
        directory = FileManager.default.temporaryDirectory
            .appending(path: "notchwho-vault-tests-\(UUID().uuidString)/NotchWho", directoryHint: .isDirectory)
        let auth = auth
        vault = BiometricVault(directory: directory, keyStore: keys, authenticate: { try await auth($0) })
    }

    private func cleanUp() { try? FileManager.default.removeItem(at: directory.deletingLastPathComponent()) }

    private func template(calibrationID: String = "calibration-v1") throws -> BiometricTemplate {
        let digest = String(repeating: "0f", count: 32)
        let unit: [Float] = [1] + Array(repeating: 0, count: 127)
        return try BiometricTemplate(embeddingModel: ModelVersion(identifier: "embed", version: "1", sha256: digest),
                                     livenessModel: ModelVersion(identifier: "pad", version: "1", sha256: digest),
                                     calibrationID: calibrationID, matcherID: "cosine-v1",
                                     embeddings: Array(repeating: unit, count: 4), observationCount: 18,
                                     createdAt: Date(timeIntervalSince1970: 1_800_000_000))
    }

    @Test func roundTripsWithRestrictedPermissionsAndNoBackup() async throws {
        defer { cleanUp() }
        #expect(!vault.hasProfile)
        #expect(try vault.load() == nil)
        let value = try template()
        try await vault.save(value, reason: "Save your face profile")
        #expect(auth.reasons == ["Save your face profile"])
        #expect(vault.hasProfile)
        #expect(try vault.load() == value)
        #expect(auth.reasons.count == 1, "Loading must never prompt")
        #expect(keys.keys.count == 1)

        let manager = FileManager.default
        let filePermissions = try manager.attributesOfItem(atPath: vault.fileURL.path)[.posixPermissions] as? Int
        let folderPermissions = try manager.attributesOfItem(atPath: directory.path)[.posixPermissions] as? Int
        #expect(filePermissions == 0o600)
        #expect(folderPermissions == 0o700)
        #expect(try vault.fileURL.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
        #expect(try directory.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
        // Ciphertext only: no embedding values in the clear.
        let raw = try Data(contentsOf: vault.fileURL)
        #expect(raw.range(of: Data("embeddings".utf8)) == nil)
        let leftovers = try manager.contentsOfDirectory(atPath: directory.path)
        #expect(leftovers == [BiometricVault.fileName])
    }

    @Test func rotatesKeyOnEverySave() async throws {
        defer { cleanUp() }
        try await vault.save(try template(), reason: "Save")
        let firstKey = try SealedProfile(parsing: Data(contentsOf: vault.fileURL)).header.keyID
        let replacement = try template(calibrationID: "calibration-v2")
        try await vault.save(replacement, reason: "Replace")
        let secondKey = try SealedProfile(parsing: Data(contentsOf: vault.fileURL)).header.keyID
        #expect(firstKey != secondKey)
        #expect(Array(keys.keys.keys) == [secondKey])
        #expect(try vault.load() == replacement)
    }

    @Test func tamperedCiphertextFails() async throws {
        defer { cleanUp() }
        try await vault.save(try template(), reason: "Save")
        var data = try Data(contentsOf: vault.fileURL)
        data[data.count - 20] ^= 0x01
        try data.write(to: vault.fileURL)
        #expect(throws: VaultError.corrupted) { try vault.load() }
    }

    @Test func editedHeaderFailsAuthentication() async throws {
        defer { cleanUp() }
        try await vault.save(try template(), reason: "Save")
        let original = try SealedProfile(parsing: Data(contentsOf: vault.fileURL))
        var header = original.header
        header.calibrationID = "calibration-v9"   // claim compatibility with another calibration
        try SealedProfile(header: header, sealed: original.sealed).serialized().write(to: vault.fileURL)
        #expect(throws: VaultError.corrupted) { try vault.load() }
    }

    @Test func fileFromAnotherVaultIsRejected() async throws {
        defer { cleanUp() }
        try await vault.save(try template(), reason: "Save")
        let otherDirectory = directory.deletingLastPathComponent().appending(path: "Other", directoryHint: .isDirectory)
        let other = BiometricVault(directory: otherDirectory, keyStore: MemoryKeyStore(), authenticate: { _ in })
        try await other.save(try template(calibrationID: "calibration-v2"), reason: "Save")
        try FileManager.default.removeItem(at: vault.fileURL)
        try FileManager.default.copyItem(at: other.fileURL, to: vault.fileURL)
        #expect(throws: VaultError.keyMissing) { try vault.load() }

        // Same key ID but a different key (forged key-ID swap) still fails.
        let foreign = try SealedProfile(parsing: Data(contentsOf: other.fileURL))
        keys.keys[foreign.header.keyID] = SymmetricKey(size: .bits256)
        #expect(throws: VaultError.corrupted) { try vault.load() }
    }

    @Test func rejectsGarbageOversizedAndSymlinkedFiles() async throws {
        defer { cleanUp() }
        try await vault.save(try template(), reason: "Save")
        let url = vault.fileURL
        try Data("not a vault".utf8).write(to: url)
        #expect(throws: VaultError.corrupted) { try vault.load() }
        try Data(count: BiometricVault.maximumFileBytes + 1).write(to: url)
        #expect(throws: VaultError.corrupted) { try vault.load() }
        try FileManager.default.removeItem(at: url)
        let target = directory.appending(path: "elsewhere")
        try Data("x".utf8).write(to: target)
        try FileManager.default.createSymbolicLink(at: url, withDestinationURL: target)
        #expect(throws: VaultError.corrupted) { try vault.load() }
    }

    @Test func deleteRemovesFileAndKeys() async throws {
        defer { cleanUp() }
        try await vault.save(try template(), reason: "Save")
        try await vault.delete(reason: "Delete your face profile")
        #expect(auth.reasons == ["Save", "Delete your face profile"])
        #expect(!vault.hasProfile)
        #expect(keys.keys.isEmpty)
        #expect(try vault.load() == nil)
        // Deleting again (nothing stored, no models, no camera) still succeeds.
        try await vault.delete(reason: "Delete")
    }

    @Test func missingKeyIsReportedNotIgnored() async throws {
        defer { cleanUp() }
        try await vault.save(try template(), reason: "Save")
        keys.keys.removeAll()
        #expect(throws: VaultError.keyMissing) { try vault.load() }
    }

    @Test func refusedAuthenticationAbortsSaveAndDelete() async throws {
        defer { cleanUp() }
        auth.failure = Denied()
        await #expect(throws: Denied.self) { try await vault.save(try template(), reason: "Save") }
        #expect(!vault.hasProfile)
        #expect(keys.keys.isEmpty)

        auth.failure = nil
        let stored = try template()
        try await vault.save(stored, reason: "Save")
        auth.failure = Denied()
        await #expect(throws: Denied.self) { try await vault.save(try template(calibrationID: "calibration-v2"), reason: "Replace") }
        await #expect(throws: Denied.self) { try await vault.delete(reason: "Delete") }
        #expect(try vault.load() == stored)
        #expect(keys.keys.count == 1)
    }

    @Test func cancelledTaskNeverWrites() async throws {
        defer { cleanUp() }
        let value = try template()
        let vault = vault
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            try await vault.save(value, reason: "Save")
        }
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(!vault.hasProfile)
        #expect(keys.keys.isEmpty)
    }
}
