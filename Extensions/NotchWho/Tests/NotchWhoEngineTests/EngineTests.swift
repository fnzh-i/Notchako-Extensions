import AppKit
import CoreVideo
import Foundation
import NotchWhoContract
import Testing
@testable import NotchWhoEngine

// MARK: - Fakes (tests only: production has no way to inject any of these)

enum Fixtures {
    static let digest = String(repeating: "a", count: 64)
    static let embeddingVersion = ModelVersion(identifier: "fake-embedding", version: "1", sha256: digest)
    static let livenessVersion = ModelVersion(identifier: "fake-liveness", version: "1", sha256: digest)
    static let calibration = ModelCalibration(calibrationID: "fake-calibration", embeddingModel: embeddingVersion,
                                              livenessModel: livenessVersion, matcherID: CosineMatcher.identifier,
                                              matchThreshold: 0.6, livenessThreshold: 0.5)
    static let preprocessing = PreprocessingConfiguration(width: 112, height: 112, alignment: .fivePointSimilarity,
                                                          channelOrder: .rgb, mean: [0, 0, 0], scale: [1, 1, 1])
    static let pixelBuffer: CVPixelBuffer = {
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(nil, 4, 4, kCVPixelFormatType_32BGRA, nil, &buffer)
        return buffer!
    }()

    /// Unit vector: e0 plus a distinct tilt per index, so neighbours are not duplicates.
    static func vector(_ index: Int, dimension: Int = 64, tilt: Float = 0.3) -> [Float] {
        var v = [Float](repeating: 0, count: dimension)
        v[0] = 1
        v[1 + index % (dimension - 1)] += tilt
        let norm = sqrt(v.reduce(0) { $0 + $1 * $1 })
        return v.map { $0 / norm }
    }

    static func template() throws -> BiometricTemplate {
        try BiometricTemplate(embeddingModel: embeddingVersion, livenessModel: livenessVersion,
                              calibrationID: calibration.calibrationID, matcherID: CosineMatcher.identifier,
                              embeddings: (0..<3).map { vector($0) })
    }

    static func sample(_ time: TimeInterval, faces: Int = 1, yawDegrees: Float = 0, pitchDegrees: Float = 0) -> FaceSample {
        FaceSample(timestamp: time, faceCount: faces, boundingBox: CGRect(x: 0.3, y: 0.3, width: 0.4, height: 0.4),
                   yaw: yawDegrees * .pi / 180, pitch: pitchDegrees * .pi / 180, roll: 0,
                   captureQuality: 0.8, luminance: 120, sharpness: 50)
    }

    static func analysis(_ time: TimeInterval, _ verdict: QualityVerdict = .usable, yaw: Float = 0) -> FaceAnalysis {
        let usable = verdict == .usable
        return FaceAnalysis(sample: sample(time, faces: verdict == .noFace ? 0 : 1, yawDegrees: yaw), verdict: verdict,
                            alignedFace: usable ? pixelBuffer : nil, livenessCrop: usable ? pixelBuffer : nil)
    }
}

final class Locked<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value
    init(_ value: Value) { self.value = value }
    func get() -> Value { lock.withLock { value } }
    func set(_ newValue: Value) { lock.withLock { value = newValue } }
    func update<T>(_ body: (inout Value) -> T) -> T { lock.withLock { body(&value) } }
}

final class FakeFrameSource: FrameSource, @unchecked Sendable {
    private let state = Locked<(starts: Int, stops: Int, running: Bool)>((0, 0, false))
    /// Kept after stop on purpose, to simulate frames that were already in flight.
    private let handler = Locked<(@Sendable (CVPixelBuffer, TimeInterval) -> Void)?>(nil)
    private let clock = Locked<TimeInterval>(100)

    var starts: Int { state.get().starts }
    var stops: Int { state.get().stops }
    var isRunning: Bool { state.get().running }

    func start(onFrame: @escaping @Sendable (CVPixelBuffer, TimeInterval) -> Void,
               onEvent: @escaping @Sendable (CameraEvent) -> Void) {
        state.update { $0.starts += 1; $0.running = true }
        handler.set(onFrame)
        onEvent(.started)
    }

    func stop(completion: @escaping @Sendable () -> Void) {
        state.update { $0.stops += 1; $0.running = false }
        completion()
    }

    /// Delivers one frame 150 ms after the previous one, only while running.
    @discardableResult
    func send() -> Bool {
        guard isRunning else { return false }
        return deliver()
    }

    /// Delivers even after stop (a late callback racing cancellation).
    @discardableResult
    func deliver() -> Bool {
        guard let onFrame = handler.get() else { return false }
        let time = clock.update { $0 += 0.15; return $0 }
        onFrame(Fixtures.pixelBuffer, time)
        return true
    }
}

final class FakeAnalyzer: FaceAnalyzing, @unchecked Sendable {
    let calls = Locked(0)
    private let script: @Sendable (Int, TimeInterval) -> FaceAnalysis
    init(_ script: @escaping @Sendable (Int, TimeInterval) -> FaceAnalysis = { _, t in Fixtures.analysis(t) }) {
        self.script = script
    }
    func analyze(_ buffer: CVPixelBuffer, at timestamp: TimeInterval,
                 embedding: PreprocessingConfiguration?, liveness: PreprocessingConfiguration?) throws -> FaceAnalysis {
        let index = calls.update { $0 += 1; return $0 - 1 }
        return script(index, timestamp)
    }
}

final class FakeEmbedder: FaceEmbeddingProvider, @unchecked Sendable {
    let modelID = "fake-embedding"
    let isValidated = true
    private let count = Locked(0)
    func embedding(for alignedFace: CVPixelBuffer) throws -> [Float] {
        Fixtures.vector(count.update { $0 += 1; return $0 })
    }
}

struct FakeLiveness: LivenessProvider {
    let modelID = "fake-liveness"
    let isValidated = true
    var score: @Sendable (TimeInterval) -> Float = { _ in 0.9 }
    func score(for face: CVPixelBuffer, timestamp: TimeInterval) throws -> Float { score(timestamp) }
}

struct FakeCatalog: ModelCatalog {
    var ready = true
    var liveness = FakeLiveness()
    var embeddingAvailability: ModelAvailability { ready ? .ready : .notInstalled }
    var livenessAvailability: ModelAvailability { ready ? .ready : .notInstalled }
    var embeddingConfiguration: ModelConfiguration? {
        ready ? ModelConfiguration(role: .embedding, version: Fixtures.embeddingVersion, file: "e.mlmodelc",
                                   inputName: "in", outputName: "out", preprocessing: Fixtures.preprocessing,
                                   embeddingDimension: 64, liveClassIndex: nil, license: "test",
                                   redistributionConfirmed: true) : nil
    }
    var livenessConfiguration: ModelConfiguration? {
        ready ? ModelConfiguration(role: .liveness, version: Fixtures.livenessVersion, file: "l.mlmodelc",
                                   inputName: "in", outputName: "out", preprocessing: Fixtures.preprocessing,
                                   embeddingDimension: nil, liveClassIndex: 1, license: "test",
                                   redistributionConfirmed: true) : nil
    }
    var calibration: ModelCalibration? { ready ? Fixtures.calibration : nil }
    var matcher: any FaceMatchingProvider { CosineMatcher() }
    var statusMessage: String { ready ? "ready" : "Models are not installed." }
    func embeddingProvider() throws -> any FaceEmbeddingProvider {
        guard ready else { throw ModelAvailabilityError.validatedModelUnavailable }
        return FakeEmbedder()
    }
    func livenessProvider() throws -> any LivenessProvider {
        guard ready else { throw ModelAvailabilityError.validatedModelUnavailable }
        return liveness
    }
}

/// Scripted decisions; records every consultation.
final class FakePolicy: VerificationDeciding, @unchecked Sendable {
    let consultations = Locked<[(evidence: Int, challenge: ChallengeOutcome)]>([])
    private let rule: @Sendable (Int, ChallengeOutcome) -> VerificationPolicy.Decision
    init(_ rule: @escaping @Sendable (Int, ChallengeOutcome) -> VerificationPolicy.Decision) { self.rule = rule }
    func decide(template: BiometricTemplate, evidence: [VerificationPolicy.Evidence],
                challenge: ChallengeOutcome, evaluatedAt: TimeInterval) -> VerificationPolicy.Decision {
        consultations.update { $0.append((evidence.count, challenge)) }
        return rule(evidence.count, challenge)
    }
}

struct FakeChallenge: LivenessChallenging {
    var deadline: TimeInterval = .infinity
    var seen = 0
    let passAfter: Int
    mutating func begin(at time: TimeInterval) -> LookDirection { deadline = time + 3; return .left }
    mutating func observe(_ sample: FaceSample) -> ChallengeOutcome {
        seen += 1
        return seen >= passAfter ? .passed : .pending
    }
}

final class PhaseLog: @unchecked Sendable {
    let phases = Locked<[NotchWhoPhase]>([])
    let outcome = Locked<NotchWhoEngine.Outcome?>(nil)
    func count(_ phase: NotchWhoPhase) -> Int { phases.get().filter { $0 == phase }.count }
}

/// Polls a condition (tests only) so asynchronous queues and one-shot timers can settle.
func eventually(_ seconds: TimeInterval = 3, _ condition: () -> Bool) async -> Bool {
    let end = Date().addingTimeInterval(seconds)
    while Date() < end {
        if condition() { return true }
        try? await Task.sleep(nanoseconds: 5_000_000)
    }
    return condition()
}

extension NotchWhoConfiguration {
    static var fast: NotchWhoConfiguration {
        var c = NotchWhoConfiguration.standard
        c.recognizedHold = 0.01; c.welcomeHold = 0.01; c.unrecognizedHold = 0.01; c.retryHold = 0.01
        return c
    }
}

let nominalConditions: @Sendable () -> FrameProcessor.Conditions = { .init(lowPower: false, thermal: .nominal) }

// MARK: - Engine

struct EngineTests {
    struct Harness {
        let engine: NotchWhoEngine
        let source = FakeFrameSource()
        let analyzer: FakeAnalyzer
        let policy: FakePolicy
        let log = PhaseLog()

        init(configuration: NotchWhoConfiguration = .fast, catalog: FakeCatalog = FakeCatalog(), retries: Int = 2,
             analyzer: FakeAnalyzer = FakeAnalyzer(), passChallengeAfter: Int = 1,
             policy: FakePolicy) throws {
            self.analyzer = analyzer
            self.policy = policy
            engine = NotchWhoEngine(configuration: configuration, template: try Fixtures.template(), catalog: catalog,
                                    maxRetries: retries, source: source, analyzer: analyzer,
                                    gate: FrameProcessor(mode: .balanced, conditions: nominalConditions),
                                    makeChallenge: { FakeChallenge(passAfter: passChallengeAfter) },
                                    makePolicy: { _, _, _, _ in policy })
            let log = log
            engine.start(onPhase: { phase in log.phases.update { $0.append(phase) } },
                         onFinish: { outcome in log.outcome.set(outcome) })
            engine.drain()
        }

        /// Feeds frames until the session reports an outcome.
        func run(maxFrames: Int = 400) async -> NotchWhoEngine.Outcome? {
            for _ in 0..<maxFrames where log.outcome.get() == nil {
                source.send()
                engine.drain()
                try? await Task.sleep(nanoseconds: 2_000_000)
            }
            _ = await eventually { log.outcome.get() != nil }
            return log.outcome.get()
        }
    }

    @Test func notReadyCatalogNeverStartsCameraOrConsultsPolicy() async throws {
        let h = try Harness(catalog: FakeCatalog(ready: false), policy: FakePolicy { _, _ in .match })
        #expect(await eventually { h.log.outcome.get() != nil })
        #expect(h.log.outcome.get() == .fallback)
        #expect(h.log.phases.get() == [.authenticationFallback])
        #expect(h.source.starts == 0)
        #expect(h.policy.consultations.get().isEmpty)
    }

    @Test func successEmitsRecognizedThenWelcomeExactlyOnceAndStopsCamera() async throws {
        let h = try Harness(policy: FakePolicy { count, _ in count >= 3 ? .match : .insufficientEvidence })
        #expect(await h.run() == .matched)
        let phases = h.log.phases.get()
        #expect(h.log.count(.recognized) == 1)
        #expect(h.log.count(.welcome) == 1)
        let recognized = try #require(phases.firstIndex(of: .recognized))
        #expect(phases.firstIndex(of: .welcome) == recognized + 1)
        #expect(Array(phases.prefix(3)) == [.initializing, .searching, .faceDetected])
        #expect(!h.source.isRunning)
        // Late frames after the match are ignored.
        let analyzed = h.analyzer.calls.get()
        h.source.deliver(); h.engine.drain()
        #expect(h.analyzer.calls.get() == analyzed)
    }

    @Test func mismatchRetriesTwiceThenFallsBack() async throws {
        let h = try Harness(policy: FakePolicy { count, _ in count >= 3 ? .noMatch : .insufficientEvidence })
        #expect(await h.run() == .fallback)
        #expect(h.log.count(.unrecognized) == 3)
        #expect(h.log.count(.retry) == 2)
        #expect(h.log.phases.get().last == .authenticationFallback)
        #expect(h.log.count(.recognized) == 0 && h.log.count(.welcome) == 0)
        #expect(!h.source.isRunning)
    }

    @Test func policyFallbackEndsImmediatelyWithoutRetry() async throws {
        let h = try Harness(policy: FakePolicy { _, _ in .nativeFallback })
        #expect(await h.run() == .fallback)
        #expect(h.log.count(.retry) == 0)
        #expect(h.log.phases.get().last == .authenticationFallback)
    }

    @Test func inconclusiveEvidenceRunsLookChallengeBeforeMatching() async throws {
        let h = try Harness(passChallengeAfter: 2,
                            policy: FakePolicy { count, challenge in challenge == .passed ? .match : .insufficientEvidence })
        #expect(await h.run() == .matched)
        let phases = h.log.phases.get()
        let challenge = try #require(phases.firstIndex(of: .livenessChallenge(.left)))
        #expect(challenge < (phases.firstIndex(of: .recognized) ?? -1))
        #expect(h.policy.consultations.get().contains { $0.challenge == .passed })
    }

    @Test func timeoutWithoutAFace() async throws {
        var configuration = NotchWhoConfiguration.fast
        configuration.verifyTimeout = 0.1
        let h = try Harness(configuration: configuration, analyzer: FakeAnalyzer { _, t in Fixtures.analysis(t, .noFace) },
                            policy: FakePolicy { _, _ in .match })
        #expect(await eventually { h.log.outcome.get() != nil })
        #expect(h.log.outcome.get() == .timeout)
        #expect(h.log.phases.get().last == .timeout)
        #expect(!h.source.isRunning)
    }

    @Test func darkFramesEndAsPoorLighting() async throws {
        var configuration = NotchWhoConfiguration.fast
        configuration.verifyTimeout = 0.15
        let h = try Harness(configuration: configuration, analyzer: FakeAnalyzer { _, t in Fixtures.analysis(t, .tooDark) },
                            policy: FakePolicy { _, _ in .match })
        for _ in 0..<4 { h.source.send(); h.engine.drain() }
        #expect(h.log.phases.get().last == .poorLighting)
        #expect(await eventually { h.log.outcome.get() != nil })
        #expect(h.log.outcome.get() == .poorLighting)
    }

    @Test func cancelDropsLateFramesAndStopsCamera() async throws {
        let h = try Harness(policy: FakePolicy { _, _ in .match })
        h.source.send(); h.engine.drain()
        let stopped = Locked(false)
        h.engine.stop { stopped.set(true) }
        h.engine.drain()
        #expect(stopped.get())
        #expect(!h.source.isRunning)
        let analyzed = h.analyzer.calls.get(), phases = h.log.phases.get()
        for _ in 0..<5 { h.source.deliver(); h.engine.drain() }
        #expect(h.analyzer.calls.get() == analyzed)
        #expect(h.log.phases.get() == phases)
        #expect(h.log.outcome.get() == nil)
        #expect(h.policy.consultations.get().isEmpty)
    }

    @Test func cameraFailureEndsAsUnavailable() async throws {
        let source = UnavailableSource()
        let engine = NotchWhoEngine(configuration: .fast, template: try Fixtures.template(), catalog: FakeCatalog(),
                                    maxRetries: 2, source: source, analyzer: FakeAnalyzer(),
                                    gate: FrameProcessor(mode: .balanced, conditions: nominalConditions),
                                    makeChallenge: { FakeChallenge(passAfter: 1) },
                                    makePolicy: { _, _, _, _ in FakePolicy { _, _ in .match } })
        let log = PhaseLog()
        engine.start(onPhase: { p in log.phases.update { $0.append(p) } }, onFinish: { log.outcome.set($0) })
        #expect(await eventually { log.outcome.get() != nil })
        #expect(log.outcome.get() == .cameraUnavailable)
        #expect(log.phases.get().last == .cameraUnavailable)
    }
}

final class UnavailableSource: FrameSource, @unchecked Sendable {
    func start(onFrame: @escaping @Sendable (CVPixelBuffer, TimeInterval) -> Void,
               onEvent: @escaping @Sendable (CameraEvent) -> Void) { onEvent(.unavailable("busy")) }
    func stop(completion: @escaping @Sendable () -> Void) { completion() }
}

// MARK: - Lifecycle

@MainActor
struct SessionCoordinatorTests {
    @Test func cancelsOnceOnSleepAndRemovesObservers() {
        let workspace = NotificationCenter(), app = NotificationCenter()
        let coordinator = SessionCoordinator(workspaceCenter: workspace, appCenter: app,
                                             thermalState: { .nominal }, watchesMemory: false)
        var reasons: [SessionCoordinator.Reason] = []
        #expect(coordinator.install { reasons.append($0) })
        workspace.post(name: NSWorkspace.willSleepNotification, object: nil)
        workspace.post(name: NSWorkspace.screensDidSleepNotification, object: nil)
        #expect(reasons == [.sleep])
        #expect(!coordinator.isInstalled)
    }

    @Test func cancelsOnTerminationAndSessionSwitch() {
        let workspace = NotificationCenter(), app = NotificationCenter()
        let coordinator = SessionCoordinator(workspaceCenter: workspace, appCenter: app,
                                             thermalState: { .nominal }, watchesMemory: false)
        var reasons: [SessionCoordinator.Reason] = []
        coordinator.install { reasons.append($0) }
        app.post(name: NSApplication.willTerminateNotification, object: nil)
        coordinator.install { reasons.append($0) }
        workspace.post(name: NSWorkspace.sessionDidResignActiveNotification, object: nil)
        #expect(reasons == [.terminating, .sessionResigned])
    }

    @Test func refusesToInstallWhenThermalCritical() {
        let coordinator = SessionCoordinator(workspaceCenter: NotificationCenter(), appCenter: NotificationCenter(),
                                             thermalState: { .critical }, watchesMemory: false)
        #expect(!coordinator.install { _ in })
        #expect(!coordinator.isInstalled)
    }
}

// MARK: - Controller

final class FakeVault: BiometricVaulting {
    var template: BiometricTemplate?
    var saves = 0, deletes = 0
    var authorizes = true
    init(template: BiometricTemplate? = nil) { self.template = template }
    var hasProfile: Bool { template != nil }
    func load() throws -> BiometricTemplate? { template }
    func save(_ template: BiometricTemplate, reason: String) async throws {
        guard authorizes else { throw NativeAuthenticationError.failed }
        saves += 1
        self.template = template
    }
    func delete(reason: String) async throws {
        guard authorizes else { throw NativeAuthenticationError.failed }
        deletes += 1
        template = nil
    }
}

@MainActor
final class World {
    var catalog = FakeCatalog()
    let vault: FakeVault
    var sources: [FakeFrameSource] = []
    var prompts: [String] = []
    var authenticationSucceeds = true
    var permission = true
    var policy = FakePolicy { count, _ in count >= 3 ? .match : .insufficientEvidence }
    var analyzer = FakeAnalyzer()
    let store: UserDefaults
    /// A defaults suite named by a path keeps its file at that path. Each world gets one in
    /// the temporary directory, so a test run adds nothing to ~/Library/Preferences.
    private let preferences = FileManager.default.temporaryDirectory
        .appendingPathComponent("notchwho-tests-\(UUID().uuidString)")

    init(enabled: Bool = true, template: BiometricTemplate? = nil) {
        vault = FakeVault(template: template)
        store = UserDefaults(suiteName: preferences.path)!
        store.set(enabled, forKey: "notchWho.enabled")
    }

    deinit { try? FileManager.default.removeItem(at: preferences.appendingPathExtension("plist")) }

    var dependencies: NotchWhoDependencies {
        NotchWhoDependencies(
            makeCatalog: { [catalog] in catalog },
            vault: vault,
            makeFrameSource: { [unowned self] _ in
                let source = FakeFrameSource()
                sources.append(source)
                return source
            },
            makeAnalyzer: { [unowned self] in analyzer },
            makeChallenge: { FakeChallenge(passAfter: 1) },
            makePolicy: { [policy] _, _, _, _ in policy },
            frameConditions: nominalConditions,
            previewSession: { _ in nil },
            cameraPermission: { [unowned self] in permission },
            authenticate: { [unowned self] reason in
                prompts.append(reason)
                guard authenticationSucceeds else { throw NativeAuthenticationError.failed }
            },
            cancelAuthentication: {},
            makeCoordinator: {
                SessionCoordinator(workspaceCenter: NotificationCenter(), appCenter: NotificationCenter(),
                                   thermalState: { .nominal }, watchesMemory: false)
            })
    }

    func controller(_ configuration: NotchWhoConfiguration = .fast) -> NotchWhoController {
        NotchWhoController(store: store, configuration: configuration, dependencies: dependencies, loadModelStatus: false)
    }

    /// Sends frames to whichever camera is running until `done`.
    func pump(until done: () -> Bool) async -> Bool {
        await eventually(5) {
            for source in sources where source.isRunning { source.send() }
            return done()
        }
    }
}

@MainActor
struct ControllerTests {
    @Test func missingModelsFailClosedWithoutCamera() async throws {
        let world = World(template: try Fixtures.template())
        world.catalog.ready = false
        let controller = world.controller()
        await controller.testRecognition()
        #expect(controller.phase == .authenticationFallback)
        #expect(!controller.modelsReady)
        #expect(controller.modelStatus == "Models are not installed.")
        #expect(world.sources.isEmpty)
        #expect(!controller.hasActiveResources)
    }

    @Test func missingProfileFailsClosedWithoutCamera() async {
        let world = World()
        let controller = world.controller()
        await controller.testRecognition()
        #expect(controller.phase == .authenticationFallback)
        #expect(world.sources.isEmpty)
    }

    @Test func disabledDoesNothing() async throws {
        let world = World(enabled: false, template: try Fixtures.template())
        let controller = world.controller()
        await controller.testRecognition()
        await controller.startEnrollment()
        await controller.checkCamera(consent: true)
        #expect(controller.phase == .idle)
        #expect(world.sources.isEmpty && world.prompts.isEmpty)
        #expect(!controller.hasActiveResources)
    }

    @Test func mirrorOwnershipBlocksCamera() async throws {
        let world = World(template: try Fixtures.template())
        let controller = world.controller()
        controller.captureIsAllowed = { false }
        await controller.testRecognition()
        #expect(controller.phase == .cameraUnavailable)
        #expect(world.sources.isEmpty)
    }

    @Test func enablingRequiresNativeAuthentication() async {
        let world = World(enabled: false)
        world.authenticationSucceeds = false
        let controller = world.controller()
        await controller.setEnabled(true)
        #expect(!controller.enabled)
        world.authenticationSucceeds = true
        await controller.setEnabled(true)
        #expect(controller.enabled)
        #expect(world.prompts.count == 2)
        #expect(world.store.bool(forKey: "notchWho.enabled"))
    }

    @Test func recognitionSessionWelcomesThenReleasesEverything() async throws {
        let world = World(template: try Fixtures.template())
        let controller = world.controller()
        var phases: [NotchWhoPhase] = []
        controller.onPhaseChange = { phases.append($0) }
        await controller.testRecognition()
        #expect(world.sources.count == 1)
        #expect(await world.pump { phases.contains(.welcome) && controller.phase == .idle })
        #expect(phases.filter { $0 == .recognized }.count == 1)
        #expect(phases.filter { $0 == .welcome }.count == 1)
        #expect(!world.sources[0].isRunning)
        #expect(!controller.hasActiveResources)
    }

    @Test func stopAndWaitHandsTheCameraBack() async throws {
        let world = World(template: try Fixtures.template())
        world.policy = FakePolicy { _, _ in .insufficientEvidence }
        let controller = world.controller()
        await controller.testRecognition()
        #expect(await eventually { world.sources.first?.isRunning == true })
        await controller.stopAndWait()
        #expect(world.sources.first?.isRunning == false)
        #expect(controller.phase == .idle)
        #expect(!controller.hasActiveResources)
    }

    @Test func performanceModeAndVerifyOnWakePersist() {
        let world = World()
        let controller = world.controller()
        controller.performanceMode = .efficient
        controller.verifyOnWake = true
        #expect(!controller.verifyOnWakeSupported)
        let reloaded = world.controller()
        #expect(reloaded.performanceMode == .efficient)
        #expect(reloaded.verifyOnWake)
    }
}
