import Foundation
import NotchWhoContract
import NotchWhoEngine

/// The part of the engine the service drives. `NotchWhoController` is the real
/// one; tests use a fake, so nothing here needs a camera, a model or a prompt.
///
/// The service watches these properties with Observation, so a conforming type
/// should be `@Observable` for status changes to reach Notchako on their own.
@MainActor
public protocol NotchWhoEngineControlling: AnyObject {
    /// The user turned recognition on (after native authentication).
    var enabled: Bool { get }
    var modelsReady: Bool { get }
    var hasProfile: Bool { get }
    /// A session, setup, prompt or camera stop is in progress.
    var isBusy: Bool { get }
    /// A test, an enrollment or a camera check is running. Prompts alone do not count.
    var isSessionRunning: Bool { get }
    var phase: NotchWhoPhase { get }

    /// Called on every phase change.
    var onPhaseChange: ((NotchWhoPhase) -> Void)? { get set }
    /// Checked before the camera starts. The service returns false while Notchako's mirror has it.
    var captureIsAllowed: @MainActor () -> Bool { get set }

    /// One verification session. Refuses, without touching the camera, when
    /// recognition is off, models are not ready or there is no profile.
    func testRecognition() async
    /// Stops whatever runs and releases the camera.
    func cancel()
    /// Like `cancel`, and returns once every camera has stopped.
    func stopAndWait() async
    /// Re-reads the installed models. No camera, prompt or inference.
    func refreshModelStatus() async
}

extension NotchWhoController: NotchWhoEngineControlling {
    public var isSessionRunning: Bool {
        if isCheckingCamera { return true }
        switch enrollmentStep {
        case .authenticating, .requestingCamera, .capturing, .processing, .verifying: return true
        case .notStarted, .completed, .failed, .cancelled: break
        }
        // A result held on screen (welcome, unrecognized) still belongs to a running session.
        return phase.isActive || (isBusy && phase != .idle)
    }
}
