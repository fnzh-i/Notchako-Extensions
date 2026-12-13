import AVFoundation
import Foundation
import NotchWhoContract

/// Active look-direction challenge (`ChallengeManager` in production).
protocol LivenessChallenging {
    var deadline: TimeInterval { get }
    mutating func begin(at time: TimeInterval) -> LookDirection
    /// `anchor` is the newest pre-challenge evidence frame; the first challenge frame
    /// must continue it. Defaults to `begin(at:)` for challenges without continuity.
    mutating func begin(at time: TimeInterval, anchor: FaceSample?) -> LookDirection
    mutating func observe(_ sample: FaceSample) -> ChallengeOutcome
}

extension LivenessChallenging {
    mutating func begin(at time: TimeInterval, anchor: FaceSample?) -> LookDirection { begin(at: time) }
}

/// The decision step of one attempt (`VerificationPolicy` in production).
protocol VerificationDeciding {
    func decide(template: BiometricTemplate, evidence: [VerificationPolicy.Evidence],
                challenge: ChallengeOutcome, evaluatedAt: TimeInterval) -> VerificationPolicy.Decision
}

/// Everything the engine, enrollment and controller touch outside their own logic.
/// Production wiring lives only in `live()`; tests build fakes field by field.
struct NotchWhoDependencies {
    /// May hash model artifacts on first use: always called off the main actor.
    var makeCatalog: @Sendable () -> any ModelCatalog
    var vault: any BiometricVaulting
    var makeFrameSource: (RecognitionPerformanceMode) -> any FrameSource
    var makeAnalyzer: () -> any FaceAnalyzing
    var makeChallenge: @Sendable () -> any LivenessChallenging
    var makePolicy: @Sendable (_ calibration: ModelCalibration, _ matcher: any FaceMatchingProvider,
                               _ sessionID: UUID, _ startedAt: TimeInterval) -> any VerificationDeciding
    /// Low Power / thermal state used to throttle (or stop) inference.
    var frameConditions: @Sendable () -> FrameProcessor.Conditions
    /// The capture session behind a source, for the optional enrollment preview only.
    var previewSession: (any FrameSource) -> AVCaptureSession?
    var cameraPermission: @MainActor () async -> Bool
    /// Native app authentication (Touch ID / password). Never a macOS unlock.
    var authenticate: @MainActor (String) async throws -> Void
    /// Dismisses a pending native prompt, if any.
    var cancelAuthentication: @MainActor () -> Void
    var makeCoordinator: @MainActor () -> SessionCoordinator

    @MainActor static func live() -> NotchWhoDependencies {
        let authenticator = LazyAuthenticator()
        return NotchWhoDependencies(
            makeCatalog: { InstalledModelCatalog() },
            // Same authenticator as every other prompt: `cancel()` dismisses it too.
            vault: BiometricVault(authenticate: { @MainActor reason in try await authenticator.value.authenticate(reason: reason) }),
            // Capture a little above the inference rate; FrameProcessor drops the rest.
            makeFrameSource: { CameraManager(fps: $0 == .efficient ? 10 : 15) },
            makeAnalyzer: { FaceAnalyzer() },
            makeChallenge: { ChallengeManager() },
            makePolicy: { VerificationPolicy(calibration: $0, matcher: $1, sessionID: $2, startedAt: $3) },
            frameConditions: { .current },
            previewSession: { ($0 as? CameraManager)?.session },
            cameraPermission: {
                switch AVCaptureDevice.authorizationStatus(for: .video) {
                case .authorized: true
                case .notDetermined: await AVCaptureDevice.requestAccess(for: .video)
                default: false
                }
            },
            authenticate: { try await authenticator.value.authenticate(reason: $0) },
            cancelAuthentication: { authenticator.cancel() },
            makeCoordinator: { SessionCoordinator() })
    }
}

extension ChallengeManager: LivenessChallenging {}
extension VerificationPolicy: VerificationDeciding {}

/// Creates `LAContext` machinery only when a prompt is actually needed.
@MainActor private final class LazyAuthenticator {
    private var authenticator: NativeAuthenticator?
    var value: NativeAuthenticator {
        if let authenticator { return authenticator }
        let made = NativeAuthenticator()
        authenticator = made
        return made
    }
    func cancel() { authenticator?.invalidate() }
}
