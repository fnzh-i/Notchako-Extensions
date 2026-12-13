import CoreGraphics
import CryptoKit
import Foundation
import NotchWhoContract
import Security
import Testing
@testable import NotchWhoEngine

/// Regression tests for the review fixes: challenge/identity binding, cancellable vault
/// writes, screen-lock cancellation, keychain fallback queries and the challenge wording.
/// Fakes only: no camera, no real Keychain, no prompts.
struct HardeningTests {
    // MARK: Challenge ↔ identity binding

    /// Fake analyzer whose face box jumps (a swapped face) from frame `jumpAt` on.
    private static func jumpingAnalyzer(at jumpAt: Int) -> FakeAnalyzer {
        FakeAnalyzer { index, time in
            let base = Fixtures.analysis(time)
            guard index >= jumpAt else { return base }
            let moved = FaceSample(timestamp: time, faceCount: 1, boundingBox: CGRect(x: 0.0, y: 0.0, width: 0.4, height: 0.4),
                                   yaw: 0, pitch: 0, roll: 0, captureQuality: 0.8, luminance: 120, sharpness: 50)
            return FaceAnalysis(sample: moved, verdict: .usable, alignedFace: base.alignedFace, livenessCrop: base.livenessCrop)
        }
    }

    @Test func passedChallengeDecidesOnlyOnFreshContinuousEvidence() async throws {
        let h = try EngineTests.Harness(passChallengeAfter: 2,
                                        policy: FakePolicy { _, challenge in challenge == .passed ? .match : .insufficientEvidence })
        #expect(await h.run() == .matched)
        let passed = h.policy.consultations.get().filter { $0.challenge == .passed }
        // Pre-challenge evidence (4 frames) is discarded; the first passed decision sees
        // exactly the minimum of new frames.
        #expect(passed.first?.evidence == NotchWhoConfiguration.fast.minimumEvidence)
    }

    @Test func faceSwapDuringChallengeNeverMatches() async throws {
        // 4 evidence frames, then the face jumps on the first challenge frame.
        let h = try EngineTests.Harness(retries: 0, analyzer: Self.jumpingAnalyzer(at: 4), passChallengeAfter: 1,
                                        policy: FakePolicy { _, challenge in challenge == .passed ? .match : .insufficientEvidence })
        #expect(await h.run() != .matched)
        #expect(h.log.count(.recognized) == 0)
        #expect(!h.policy.consultations.get().contains { $0.challenge == .passed })
    }

    @Test func faceSwapAfterChallengeNeverMatches() async throws {
        // Challenge passes on frame 5 (index 4); the face jumps right after it.
        let h = try EngineTests.Harness(retries: 0, analyzer: Self.jumpingAnalyzer(at: 5), passChallengeAfter: 1,
                                        policy: FakePolicy { _, challenge in challenge == .passed ? .match : .insufficientEvidence })
        #expect(await h.run() != .matched)
        #expect(h.log.count(.recognized) == 0)
        #expect(!h.policy.consultations.get().contains { $0.challenge == .passed })
    }

    @Test func challengeAnchorRejectsADifferentFirstFace() {
        let anchor = Fixtures.sample(1.0)
        var manager = ChallengeManager(choose: { _ in .left })
        _ = manager.begin(at: 1.0, anchor: anchor)
        let elsewhere = FaceSample(timestamp: 1.1, faceCount: 1, boundingBox: CGRect(x: 0, y: 0, width: 0.4, height: 0.4),
                                   yaw: 0, pitch: 0, roll: 0, captureQuality: 0.8, luminance: 120, sharpness: 50)
        #expect(manager.observe(elsewhere) == .failed)

        var continuous = ChallengeManager(choose: { _ in .left })
        _ = continuous.begin(at: 1.0, anchor: anchor)
        #expect(continuous.observe(Fixtures.sample(1.1)) == .pending)
    }

    // MARK: Vault cancellation

    private final class MemoryKeyStore: VaultKeyStoring {
        var keys: [UUID: SymmetricKey] = [:]
        func key(for id: UUID) throws -> SymmetricKey? { keys[id] }
        func store(_ key: SymmetricKey, for id: UUID) throws { keys[id] = key }
        func removeAll(except kept: UUID?) throws { keys = keys.filter { $0.key == kept } }
    }

    @Test func cancelledSaveWritesNothingEvenIfApprovalArrivesLate() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "notchwho-hardening-\(UUID().uuidString)/NotchWho", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory.deletingLastPathComponent()) }
        let keys = MemoryKeyStore()
        // "Approves" only once the task was cancelled: the worst-case race.
        let vault = BiometricVault(directory: directory, keyStore: keys, authenticate: { _ in
            while !Task.isCancelled { await Task.yield() }
        })
        let template = try Fixtures.template()
        let save = Task { try await vault.save(template, reason: "Save") }
        save.cancel()
        await #expect(throws: CancellationError.self) { try await save.value }
        #expect(!vault.hasProfile)
        #expect(keys.keys.isEmpty)
    }

    // MARK: Keychain fallback

    @Test func keychainQueriesSplitDataProtectionFromLoginKeychain() {
        let id = UUID()
        let modern = KeychainVaultKeyStore.query(id, dataProtection: true)
        #expect(modern[kSecUseDataProtectionKeychain as String] as? Bool == true)
        #expect(modern[kSecAttrSynchronizable as String] as? Bool == false)
        let legacy = KeychainVaultKeyStore.query(id, dataProtection: false)
        #expect(legacy[kSecUseDataProtectionKeychain as String] == nil)
        #expect(legacy[kSecAttrService as String] as? String == KeychainVaultKeyStore.service)
        #expect(legacy[kSecAttrAccount as String] as? String == id.uuidString)
    }

    // MARK: Challenge wording

    /// How far the mascot's eyes move for a challenge is checked in Notchako, where the mascot is drawn.
    @Test func challengeInstructionsNameTheirDirection() {
        #expect(LookDirection.left.instruction.contains("left"))
        #expect(LookDirection.right.instruction.contains("right"))
    }
}

@MainActor
struct HardeningLifecycleTests {
    @Test func screenLockCancelsTheSession() {
        let lock = NotificationCenter()
        let coordinator = SessionCoordinator(workspaceCenter: NotificationCenter(), appCenter: NotificationCenter(),
                                             lockCenter: lock, thermalState: { .nominal }, watchesMemory: false)
        var reasons: [SessionCoordinator.Reason] = []
        #expect(coordinator.install { reasons.append($0) })
        lock.post(name: SessionCoordinator.screenLocked, object: nil)
        #expect(reasons == [.screenLocked])
        #expect(!coordinator.isInstalled)
    }

    @Test func cameraCheckRefusesWhenTheMacIsTooHot() async throws {
        let world = World()
        var dependencies = world.dependencies
        dependencies.makeCoordinator = {
            SessionCoordinator(workspaceCenter: NotificationCenter(), appCenter: NotificationCenter(),
                               lockCenter: NotificationCenter(), thermalState: { .critical }, watchesMemory: false)
        }
        var permissionAsked = false
        dependencies.cameraPermission = { permissionAsked = true; return true }
        let controller = NotchWhoController(store: world.store, configuration: .fast, dependencies: dependencies,
                                            loadModelStatus: false)
        await controller.checkCamera(consent: true)
        #expect(!permissionAsked)
        #expect(!controller.isCheckingCamera)
        #expect(controller.state == .cameraUnavailable)
        #expect(!controller.hasActiveResources)
    }
}
