import Foundation
import os

/// Gatekeeper between the camera and inference: throttles to the inference rate and
/// allows at most one frame in flight. Thread-safe; call `admit` from the camera
/// queue and `complete` from wherever inference finishes.
final class FrameProcessor: @unchecked Sendable {
    enum Admission: Equatable { case accept, skip, stop }

    struct Conditions: Equatable {
        var lowPower: Bool
        var thermal: ProcessInfo.ThermalState
        static var current: Conditions {
            Conditions(lowPower: ProcessInfo.processInfo.isLowPowerModeEnabled, thermal: ProcessInfo.processInfo.thermalState)
        }
    }

    private struct State { var lastAccepted: TimeInterval = -.infinity; var inFlight = false }
    private let state = OSAllocatedUnfairLock(initialState: State())
    private let mode: RecognitionPerformanceMode
    private let conditions: @Sendable () -> Conditions

    init(mode: RecognitionPerformanceMode, conditions: @escaping @Sendable () -> Conditions = { .current }) {
        self.mode = mode
        self.conditions = conditions
    }

    /// Minimum spacing between analysed frames, or nil when analysis must stop.
    /// Rate halves under Low Power Mode or serious thermal pressure; critical stops.
    static func interval(for mode: RecognitionPerformanceMode, conditions: Conditions) -> TimeInterval? {
        switch conditions.thermal {
        case .critical: return nil
        case .serious: return 2 / mode.inferenceFPS
        default: return (conditions.lowPower ? 2 : 1) / mode.inferenceFPS
        }
    }

    /// `timestamp` must come from the monotonic `systemUptime` clock.
    /// On `.accept` the caller owns the in-flight slot and must call `complete()`.
    func admit(at timestamp: TimeInterval) -> Admission {
        guard let interval = Self.interval(for: mode, conditions: conditions()) else { return .stop }
        return state.withLock { state in
            // Tiny tolerance so a 15 fps source isn't aliased down by timer jitter.
            guard !state.inFlight, timestamp - state.lastAccepted >= interval * 0.95 else { return .skip }
            state.inFlight = true
            state.lastAccepted = timestamp
            return .accept
        }
    }

    func complete() {
        state.withLock { $0.inFlight = false }
    }

    /// Forgets timing so a new session starts immediately.
    func reset() {
        state.withLock { $0 = State() }
    }
}
