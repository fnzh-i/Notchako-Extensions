import Foundation
import NotchWhoContract
import NotchWhoService
import Observation

/// A NotchWho engine that plays a fixed list of phases instead of opening the
/// camera. The service drives it exactly like the real controller: a test runs
/// the script, `cancel` stops it at once and goes back to idle.
@Observable
@MainActor
public final class ScriptedEngine: NotchWhoEngineControlling {
    /// The successful session the real engine shows most often.
    public nonisolated static let defaultScript: [NotchWhoPhase] = [.initializing, .searching, .faceDetected, .verifying, .recognized]

    public var enabled = true
    public var modelsReady = true
    public var hasProfile = true
    public private(set) var isBusy = false
    public private(set) var isSessionRunning = false
    public private(set) var phase: NotchWhoPhase = .idle

    @ObservationIgnored public var onPhaseChange: ((NotchWhoPhase) -> Void)?
    @ObservationIgnored public var captureIsAllowed: @MainActor () -> Bool = { true }
    /// Called for every step, for the harness's event lines.
    @ObservationIgnored public var onNote: ((String) -> Void)?

    @ObservationIgnored public let script: [NotchWhoPhase]
    /// Time each phase stays before the next one.
    @ObservationIgnored public let interval: TimeInterval
    /// Time the last phase (the result) stays before the engine goes idle.
    @ObservationIgnored public let resultHold: TimeInterval
    /// Bumped by `cancel` and by every new session, so an old one stops at its next step.
    @ObservationIgnored private var generation = 0
    @ObservationIgnored public private(set) var sessionsStarted = 0

    public init(script: [NotchWhoPhase] = ScriptedEngine.defaultScript, interval: TimeInterval = 0.3,
                resultHold: TimeInterval = 0.5) {
        self.script = script
        self.interval = interval
        self.resultHold = resultHold
    }

    public func testRecognition() async {
        guard !isBusy else { return }
        generation += 1
        let session = generation
        sessionsStarted += 1
        isBusy = true
        isSessionRunning = true
        onNote?("test-started")
        // Like the real engine: the camera is never started while the mirror holds it.
        let steps = captureIsAllowed() ? script : [.cameraUnavailable]
        for (index, step) in steps.enumerated() {
            guard generation == session else { return }
            show(step)
            let wait = index == steps.count - 1 ? resultHold : interval
            try? await Task.sleep(for: .seconds(wait), tolerance: .milliseconds(10))
        }
        guard generation == session else { return }
        finish("test-ended")
    }

    public func cancel() {
        guard isBusy || phase != .idle else { return }
        generation += 1
        finish("test-cancelled")
    }

    public func stopAndWait() async {
        cancel()
    }

    public func refreshModelStatus() async {}

    private func finish(_ note: String) {
        isBusy = false
        isSessionRunning = false
        show(.idle)
        onNote?(note)
    }

    private func show(_ new: NotchWhoPhase) {
        guard new != phase else { return }
        phase = new
        onNote?("phase name=\(new.scriptName)")
        onPhaseChange?(new)
    }
}

extension NotchWhoPhase {
    /// The name used on the command line and in event lines.
    public var scriptName: String {
        switch self {
        case .idle: "idle"
        case .initializing: "initializing"
        case .searching: "searching"
        case .faceDetected: "faceDetected"
        case .verifying: "verifying"
        case .livenessChallenge(let direction): "livenessChallenge-\(direction.rawValue)"
        case .recognized: "recognized"
        case .welcome: "welcome"
        case .unrecognized: "unrecognized"
        case .retry: "retry"
        case .poorLighting: "poorLighting"
        case .timeout: "timeout"
        case .cameraUnavailable: "cameraUnavailable"
        case .authenticationFallback: "authenticationFallback"
        }
    }

    public init?(scriptName: String) {
        let simple: [NotchWhoPhase] = [.idle, .initializing, .searching, .faceDetected, .verifying, .recognized, .welcome,
                                       .unrecognized, .retry, .poorLighting, .timeout, .cameraUnavailable,
                                       .authenticationFallback]
        if let match = simple.first(where: { $0.scriptName == scriptName }) {
            self = match
        } else if let direction = LookDirection.allCases.first(where: { "livenessChallenge-\($0.rawValue)" == scriptName }) {
            self = .livenessChallenge(direction)
        } else {
            return nil
        }
    }

    /// Parses `initializing,searching,…`. The idle phase is not allowed: the engine goes idle by itself.
    public static func script(_ text: String) -> [NotchWhoPhase]? {
        let phases = text.split(separator: ",").map { NotchWhoPhase(scriptName: String($0)) }
        guard !phases.isEmpty, phases.allSatisfy({ $0 != nil && $0 != .idle }) else { return nil }
        return phases.compactMap { $0 }
    }
}
