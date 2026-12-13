import CryptoKit
import Foundation
import Security

/// Stores the 256-bit vault keys. Keys are addressed by a random key ID so a new
/// key can be written before the old file is replaced (rotation on every save
/// never leaves the current profile without its key).
protocol VaultKeyStoring: AnyObject {
    func key(for id: UUID) throws -> SymmetricKey?
    func store(_ key: SymmetricKey, for id: UUID) throws
    /// Removes every vault key, or every key except `kept`.
    func removeAll(except kept: UUID?) throws
}

/// The single production storage path for the facial template: a CryptoKit AES-GCM
/// sealed file in Application Support, keyed by a random key held in the Data
/// Protection Keychain (`WhenUnlockedThisDeviceOnly`, never synchronised).
///
/// `load()` never prompts, so a verification session does not ask for Touch ID, but the
/// key is only readable while the Mac is unlocked. `save` and `delete` require a fresh
/// native authentication first. This is an app-level gate: it protects the user's
/// profile from casual changes, it is not an OS-level unlock and grants nothing beyond it.
final class BiometricVault: BiometricVaulting {
    /// NotchWho's own Application Support folder. Nothing Notchako stored is read from here.
    static var defaultDirectory: URL {
        URL.applicationSupportDirectory.appending(path: "NotchWho", directoryHint: .isDirectory)
    }
    static let fileName = "profile.sealed"
    /// Template payload plus header, nonce and tag; anything larger is rejected unread.
    static let maximumFileBytes = BiometricTemplate.maximumEncodedBytes + 4_096

    let directory: URL
    private let keyStore: VaultKeyStoring
    private let authenticate: (String) async throws -> Void
    private let lock = NSLock()

    var fileURL: URL { directory.appending(path: Self.fileName, directoryHint: .notDirectory) }

    /// Production: Keychain key store and a fresh `NativeAuthenticator` per operation.
    convenience init() {
        self.init(authenticate: { reason in try await BiometricVault.nativeAuthentication(reason) })
    }

    /// Production with a shared authenticator, so the app's cancel can dismiss the
    /// save/delete prompt (see `NotchWhoDependencies.live()`).
    convenience init(authenticate: @escaping (String) async throws -> Void) {
        self.init(directory: Self.defaultDirectory, keyStore: KeychainVaultKeyStore(), authenticate: authenticate)
    }

    /// Test seam: temp directory, in-memory keys and a fake authenticator.
    init(directory: URL, keyStore: VaultKeyStoring, authenticate: @escaping (String) async throws -> Void) {
        self.directory = directory
        self.keyStore = keyStore
        self.authenticate = authenticate
    }

    @MainActor private static func nativeAuthentication(_ reason: String) async throws {
        try await NativeAuthenticator().authenticate(reason: reason)
    }

    var hasProfile: Bool { FileManager.default.fileExists(atPath: fileURL.path) }

    // MARK: - Read (no prompt)

    func load() throws -> BiometricTemplate? {
        try lock.withLock {
            let url = fileURL
            guard let values = try? url.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey, .fileSizeKey])
            else { return nil }   // no profile
            guard values.isSymbolicLink != true, values.isRegularFile == true,
                  let size = values.fileSize, size <= Self.maximumFileBytes else { throw VaultError.corrupted }
            let file = try SealedProfile(parsing: Data(contentsOf: url))
            guard let key = try keyStore.key(for: file.header.keyID) else { throw VaultError.keyMissing }
            let plaintext: Data
            do {
                plaintext = try AES.GCM.open(AES.GCM.SealedBox(combined: file.sealed), using: key,
                                             authenticating: file.authenticatedData)
            } catch { throw VaultError.corrupted }
            let template = try BiometricTemplate.decode(plaintext)
            // The plaintext header is authenticated; it must also describe this template.
            guard file.header.matches(template) else { throw VaultError.corrupted }
            return template
        }
    }

    // MARK: - Write / delete (native authentication required)

    func save(_ template: BiometricTemplate, reason: String) async throws {
        let payload = try template.encoded()
        _ = try BiometricTemplate.decode(payload)   // read-back validation before prompting
        try await authenticate(reason)
        try Task.checkCancellation()
        try lock.withLock {
            // Fresh key for every save; the previous key is removed only after the new file lands.
            let keyID = UUID()
            let key = SymmetricKey(size: .bits256)
            let header = SealedProfile.Header(template: template, keyID: keyID)
            var file = try SealedProfile(header: header, sealed: Data())
            guard let box = try AES.GCM.seal(payload, using: key, authenticating: file.authenticatedData).combined
            else { throw VaultError.corrupted }
            file.sealed = box
            try keyStore.store(key, for: keyID)
            do {
                try prepareDirectory()
                try writeAtomically(file.serialized())
            } catch {
                try? keyStore.removeAll(except: try? currentKeyID())
                throw error
            }
            try? keyStore.removeAll(except: keyID)   // stale keys are harmless if this fails
        }
    }

    /// Works without models, camera permission or a readable profile.
    func delete(reason: String) async throws {
        try await authenticate(reason)
        try Task.checkCancellation()
        try lock.withLock {
            var failure: Error?
            do { try FileManager.default.removeItem(at: fileURL) }
            catch CocoaError.fileNoSuchFile {}
            catch { failure = error }
            do { try keyStore.removeAll(except: nil) } catch { failure = failure ?? error }
            if let failure { throw failure }
        }
    }

    // MARK: - File handling

    /// Key ID of the file currently on disk, used to keep its key when a save fails.
    private func currentKeyID() throws -> UUID? {
        guard let data = try? Data(contentsOf: fileURL) else { return nil }
        return try SealedProfile(parsing: data).header.keyID
    }

    private func prepareDirectory() throws {
        let manager = FileManager.default
        try manager.createDirectory(at: directory, withIntermediateDirectories: true,
                                    attributes: [.posixPermissions: 0o700])
        try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        var folder = directory
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try folder.setResourceValues(values)
    }

    /// Temp file created 0600 in the same directory, then rename(2) over the old file.
    private func writeAtomically(_ data: Data) throws {
        let temp = directory.appending(path: ".\(Self.fileName).\(UUID().uuidString)", directoryHint: .notDirectory)
        guard FileManager.default.createFile(atPath: temp.path, contents: data,
                                             attributes: [.posixPermissions: 0o600]) else {
            throw VaultError.writeFailed
        }
        do {
            var tempURL = temp
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try tempURL.setResourceValues(values)
            guard rename(temp.path, fileURL.path) == 0 else { throw VaultError.writeFailed }
        } catch {
            try? FileManager.default.removeItem(at: temp)
            throw error
        }
        var final = fileURL
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try final.setResourceValues(values)
    }
}

/// On-disk layout: "NWV1" | UInt16 header length (big-endian) | header JSON | AES-GCM combined box.
/// Everything before the box is the AES-GCM associated data, so editing the header (or
/// pairing the box with another profile's header) fails authentication.
struct SealedProfile {
    static let magic = Data("NWV1".utf8)

    struct Header: Codable, Equatable {
        var format = 1
        var keyID: UUID
        var schemaVersion: Int
        var embeddingModel: ModelVersion
        var livenessModel: ModelVersion
        var calibrationID: String
        var matcherID: String

        init(template: BiometricTemplate, keyID: UUID) {
            self.keyID = keyID
            schemaVersion = template.schemaVersion
            embeddingModel = template.embeddingModel
            livenessModel = template.livenessModel
            calibrationID = template.calibrationID
            matcherID = template.matcherID
        }

        func matches(_ template: BiometricTemplate) -> Bool {
            format == 1 && schemaVersion == template.schemaVersion && embeddingModel == template.embeddingModel
                && livenessModel == template.livenessModel && calibrationID == template.calibrationID
                && matcherID == template.matcherID
        }
    }

    var header: Header
    var sealed: Data
    private(set) var authenticatedData: Data

    init(header: Header, sealed: Data) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let json = try encoder.encode(header)
        guard json.count <= Int(UInt16.max) else { throw VaultError.corrupted }
        self.header = header
        self.sealed = sealed
        authenticatedData = Self.magic + withUnsafeBytes(of: UInt16(json.count).bigEndian) { Data($0) } + json
    }

    init(parsing data: Data) throws {
        let bytes = [UInt8](data)
        guard bytes.count > 6, Data(bytes[0..<4]) == Self.magic else { throw VaultError.corrupted }
        let length = Int(bytes[4]) << 8 | Int(bytes[5])
        guard length > 0, bytes.count > 6 + length else { throw VaultError.corrupted }
        let json = Data(bytes[6..<(6 + length)])
        guard let header = try? JSONDecoder().decode(Header.self, from: json), header.format == 1 else {
            throw VaultError.corrupted
        }
        self.header = header
        sealed = Data(bytes[(6 + length)...])
        // Authenticate the bytes as stored, not a re-encoding.
        authenticatedData = Data(bytes[0..<(6 + length)])
    }

    func serialized() -> Data { authenticatedData + sealed }
}

/// Prefers the Data Protection Keychain (`WhenUnlockedThisDeviceOnly`, never synchronised,
/// no access group, NotchWho's own service). No user-presence ACL: reading must not prompt.
///
/// On macOS the Data Protection Keychain needs a provisioning-profile-backed
/// `keychain-access-groups` / application-identifier entitlement. A build signed without
/// one gets `errSecMissingEntitlement` from the keychain; keys then go to the
/// file-based login keychain under the same service, whose default ACL trusts only this
/// app's code signature. Reads and deletes cover both, so switching signing never strands a key.
final class KeychainVaultKeyStore: VaultKeyStoring {
    static let service = "dev.fnsh.notchwho.vault.v1"

    /// Sticky per process: the entitlement cannot change while the binary runs.
    private var dataProtectionAvailable = true
    private let lock = NSLock()

    static func query(_ id: UUID?, dataProtection: Bool) -> [String: Any] {
        var query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: service]
        if dataProtection {
            query[kSecUseDataProtectionKeychain as String] = true
            query[kSecAttrSynchronizable as String] = false
        }
        if let id { query[kSecAttrAccount as String] = id.uuidString }
        return query
    }

    /// The keychains to use, preferred first.
    private var keychains: [Bool] { lock.withLock { dataProtectionAvailable ? [true, false] : [false] } }

    private func noteMissingEntitlement(_ status: OSStatus) -> Bool {
        guard status == errSecMissingEntitlement else { return false }
        lock.withLock { dataProtectionAvailable = false }
        return true
    }

    func key(for id: UUID) throws -> SymmetricKey? {
        for dataProtection in keychains {
            var query = Self.query(id, dataProtection: dataProtection)
            query[kSecReturnData as String] = true
            query[kSecMatchLimit as String] = kSecMatchLimitOne
            var result: CFTypeRef?
            let status = SecItemCopyMatching(query as CFDictionary, &result)
            if status == errSecItemNotFound || noteMissingEntitlement(status) { continue }
            guard status == errSecSuccess, let data = result as? Data else { throw VaultError.keychain(status) }
            guard data.count == 32 else { throw VaultError.corrupted }
            return SymmetricKey(data: data)
        }
        return nil
    }

    func store(_ key: SymmetricKey, for id: UUID) throws {
        for dataProtection in keychains {
            var add = Self.query(id, dataProtection: dataProtection)
            // Accessibility classes exist only in the Data Protection Keychain.
            if dataProtection { add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly }
            add[kSecValueData as String] = key.withUnsafeBytes { Data($0) }
            let status = SecItemAdd(add as CFDictionary, nil)
            if dataProtection, noteMissingEntitlement(status) { continue }
            guard status == errSecSuccess else { throw VaultError.keychain(status) }
            return
        }
        throw VaultError.keychain(errSecMissingEntitlement)
    }

    func removeAll(except kept: UUID?) throws {
        for dataProtection in keychains { try removeAll(except: kept, dataProtection: dataProtection) }
    }

    private func removeAll(except kept: UUID?, dataProtection: Bool) throws {
        guard let kept else {
            let status = SecItemDelete(Self.query(nil, dataProtection: dataProtection) as CFDictionary)
            if noteMissingEntitlement(status) { return }
            guard status == errSecSuccess || status == errSecItemNotFound else { throw VaultError.keychain(status) }
            return
        }
        var list = Self.query(nil, dataProtection: dataProtection)
        list[kSecReturnAttributes as String] = true
        list[kSecMatchLimit as String] = kSecMatchLimitAll
        var result: CFTypeRef?
        let status = SecItemCopyMatching(list as CFDictionary, &result)
        if status == errSecItemNotFound || noteMissingEntitlement(status) { return }
        guard status == errSecSuccess, let items = result as? [[String: Any]] else { throw VaultError.keychain(status) }
        for account in items.compactMap({ $0[kSecAttrAccount as String] as? String })
        where account != kept.uuidString {
            guard let id = UUID(uuidString: account) else { continue }
            let deleted = SecItemDelete(Self.query(id, dataProtection: dataProtection) as CFDictionary)
            guard deleted == errSecSuccess || deleted == errSecItemNotFound else { throw VaultError.keychain(deleted) }
        }
    }
}

enum VaultError: Error, LocalizedError, Equatable {
    case keychain(OSStatus), keyMissing, corrupted, writeFailed
    var errorDescription: String? {
        switch self {
        case .keyMissing, .corrupted: "The facial profile is unreadable. Delete it and set it up again."
        case .keychain, .writeFailed: "The facial profile could not be accessed securely."
        }
    }
}
