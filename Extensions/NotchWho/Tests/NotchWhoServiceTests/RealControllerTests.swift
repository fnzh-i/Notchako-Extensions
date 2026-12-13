import CoreVideo
import Foundation
import NotchakoExtensionKit
import NotchakoExtensionRuntime
import NotchWhoContract
import Testing
@testable import NotchWhoEngine
@testable import NotchWhoService

// The real controller behind the service, with stand-ins for everything that
// would touch hardware. It must refuse a test from Notchako without creating a
// camera or asking for camera access when recognition is off, models are
// missing or no profile exists.

private enum Fixtures {
    static let digest = String(repeating: "a", count: 64)
    static let embedding = ModelVersion(identifier: "fake-embedding", version: "1", sha256: digest)
    static let liveness = ModelVersion(identifier: "fake-liveness", version: "1", sha256: digest)
    static let calibration = ModelCalibration(calibrationID: "fake-calibration", embeddingModel: embedding,
                                              livenessModel: liveness, matcherID: CosineMatcher.identifier,
                                              matchThreshold: 0.6, livenessThreshold: 0.5)
    static let preprocessing = PreprocessingConfiguration(width: 112, height: 112, alignment: .fivePointSimilarity,
                                                          channelOrder: .rgb, mean: [0, 0, 0], scale: [1, 1, 1])
}

private struct StubCatalog: ModelCatalog {
    var ready: Bool
    var embeddingAvailability: ModelAvailability { ready ? .ready : .notInstalled }
    var livenessAvailability: ModelAvailability { ready ? .ready : .notInstalled }
    var embeddingConfiguration: ModelConfiguration? {
        ready ? ModelConfiguration(role: .embedding, version: Fixtures.embedding, file: "e.mlmodelc",
                                   inputName: "in", outputName: "out", preprocessing: Fixtures.preprocessing,
                                   embeddingDimension: 64, liveClassIndex: nil, license: "test",
                                   redistributionConfirmed: true) : nil
    }
    var livenessConfiguration: ModelConfiguration? {
        ready ? ModelConfiguration(role: .liveness, version: Fixtures.liveness, file: "l.mlmodelc",
                                   inputName: "in", outputName: "out", preprocessing: Fixtures.preprocessing,
                                   embeddingDimension: nil, liveClassIndex: 1, license: "test",
                                   redistributionConfirmed: true) : nil
    }
    var calibration: ModelCalibration? { ready ? Fixtures.calibration : nil }
    var matcher: any FaceMatchingProvider { CosineMatcher() }
    var statusMessage: String { ready ? "ready" : "Models are not installed." }
    func embeddingProvider() throws -> any FaceEmbeddingProvider { throw ModelAvailabilityError.validatedModelUnavailable }
    func livenessProvider() throws -> any LivenessProvider { throw ModelAvailabilityError.validatedModelUnavailable }
}

private final class EmptyVault: BiometricVaulting {
    var hasProfile: Bool { false }
    func load() throws -> BiometricTemplate? { nil }
    func save(_ template: BiometricTemplate, reason: String) async throws {}
    func delete(reason: String) async throws {}
}

/// Never opens anything; only counted if the controller ever asks for a camera.
private final class NullSource: FrameSource, @unchecked Sendable {
    func start(onFrame: @escaping @Sendable (CVPixelBuffer, TimeInterval) -> Void,
               onEvent: @escaping @Sendable (CameraEvent) -> Void) {}
    func stop(completion: @escaping @Sendable () -> Void) { completion() }
}

/// Counts every way the controller could reach the camera.
@MainActor
private final class CameraProbe {
    var sources = 0
    var permissionChecks = 0
    var prompts = 0
}

@MainActor
private func controller(enabled: Bool, modelsReady: Bool, probe: CameraProbe) -> NotchWhoController {
    let store = UserDefaults(suiteName: "notchwho.service.tests.\(UUID().uuidString)")!
    store.set(enabled, forKey: "notchWho.enabled")
    let dependencies = NotchWhoDependencies(
        makeCatalog: { StubCatalog(ready: modelsReady) },
        vault: EmptyVault(),
        makeFrameSource: { _ in
            MainActor.assumeIsolated { probe.sources += 1 }
            return NullSource()
        },
        makeAnalyzer: { FaceAnalyzer() },
        makeChallenge: { ChallengeManager() },
        makePolicy: { VerificationPolicy(calibration: $0, matcher: $1, sessionID: $2, startedAt: $3) },
        frameConditions: { .init(lowPower: false, thermal: .nominal) },
        previewSession: { _ in nil },
        cameraPermission: {
            probe.permissionChecks += 1
            return false
        },
        authenticate: { _ in probe.prompts += 1 },
        cancelAuthentication: {},
        makeCoordinator: {
            SessionCoordinator(workspaceCenter: NotificationCenter(), appCenter: NotificationCenter(),
                               thermalState: { .nominal }, watchesMemory: false)
        })
    return NotchWhoController(store: store, configuration: .standard, dependencies: dependencies, loadModelStatus: false)
}

@MainActor
struct RealControllerTests {
    @Test(arguments: [(false, false), (true, false), (true, true)])
    func startTestIsRefusedBeforeTheCamera(enabled: Bool, modelsReady: Bool) async throws {
        // (off), (on, no models), (on, models, no profile): every case must refuse.
        let probe = CameraProbe()
        let engine = controller(enabled: enabled, modelsReady: modelsReady, probe: probe)
        let service = NotchWhoService(engine: engine, camera: FakeCamera(), manifest: { try packageManifest() },
                                      validator: trustingValidator,
                                      socketDirectory: { _ in URL(fileURLWithPath: ".") }, clock: ManualClock())
        service.start(listening: false)
        let (companionEnd, hostEnd) = ExtensionInMemoryTransport.pair()
        service.accept(companionEnd)
        let host = try await ExtensionHostConnection.open(
            transport: hostEnd, descriptor: NotchWhoExtension.descriptor, host: testHost,
            validator: trustingValidator, acceptedEventTopics: notchWhoEventTopics)
        let log = EventLog()
        let reader = Task { for await event in host.events { log.append(event) } }

        try host.send(ExtensionCommand(NotchWhoCommand(action: .startTest)))
        if enabled {
            // The notch is told to fall back to native authentication.
            #expect(await eventually { log.decoded(NotchWhoPhaseEvent.self).contains { $0.phase == .authenticationFallback } })
        } else {
            try host.send(ExtensionCommand(ExtensionLifecycleCommand(action: .reportStatus)))
            #expect(await eventually { log.decoded(ExtensionStatusReport.self).count >= 2 })
            #expect(engine.phase == .idle)
        }
        await settle()
        #expect(probe.sources == 0)
        #expect(probe.permissionChecks == 0)
        #expect(probe.prompts == 0)
        #expect(!engine.isSessionRunning)

        reader.cancel()
        await service.stop()
    }
}
