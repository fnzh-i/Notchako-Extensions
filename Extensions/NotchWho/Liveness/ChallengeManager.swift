import Foundation
import NotchWhoContract

/// One randomized "look this way" challenge per verification session.
///
/// Flow: `begin(at:)` picks a direction (never the previous one) and starts a ~3 s
/// deadline. `observe(_:)` first needs a short frontal baseline, then a head movement of
/// at least `requiredDegrees` in the requested direction relative to that baseline.
/// Any second face, wrong-direction movement, implausible jump (box teleport or instant
/// pose flip, typical of swapping photos or screens) or non-monotonic time fails it.
/// A passed challenge is only one input to liveness; it never suffices on its own.
struct ChallengeManager {
    static let timeLimit: TimeInterval = 3
    static let requiredDegrees: Float = 12
    /// Baseline frames must be within this of frontal on both axes.
    static let frontalDegrees: Float = 10
    static let baselineFrames = 2
    /// Movement must take at least this long from the end of the baseline (no one-frame flips).
    static let minimumMovementTime: TimeInterval = 0.15

    /// Sign convention for Vision angles: the user looking toward screen-left makes yaw
    /// more negative, looking up makes pitch more negative. Verify on device with
    /// `FaceAnalyzer`; tests pin this convention.
    static func displacement(toward direction: LookDirection, yaw: Float, pitch: Float) -> (along: Float, across: Float) {
        switch direction {
        case .left: (-yaw, pitch)
        case .right: (yaw, pitch)
        case .up: (-pitch, yaw)
        case .down: (pitch, yaw)
        }
    }

    private let choose: ([LookDirection]) -> LookDirection
    private(set) var direction: LookDirection?
    private(set) var outcome: ChallengeOutcome = .failed   // nothing passes before begin()
    private(set) var deadline: TimeInterval = 0
    private var startedAt: TimeInterval = 0
    private var lastDirection: LookDirection?
    private var previous: FaceSample?
    private var lastTimestamp = -TimeInterval.infinity
    private var baseline: [(yaw: Float, pitch: Float)] = []
    private var baselineEndedAt: TimeInterval?

    init() {
        choose = { candidates in
            var generator = SystemRandomNumberGenerator()
            return candidates.randomElement(using: &generator)!
        }
    }

    /// Test seam for deterministic direction choice.
    init(choose: @escaping ([LookDirection]) -> LookDirection) { self.choose = choose }

    mutating func begin(at time: TimeInterval) -> LookDirection { begin(at: time, anchor: nil) }

    /// `anchor` (the last evidence frame) seeds the continuity check, so the first
    /// challenge frame must be the same face that produced the evidence.
    mutating func begin(at time: TimeInterval, anchor: FaceSample?) -> LookDirection {
        let candidates = LookDirection.allCases.filter { $0 != lastDirection }
        let picked = choose(candidates)
        let next = candidates.contains(picked) ? picked : candidates[0]
        direction = next
        lastDirection = next
        startedAt = time
        deadline = time.isFinite ? time + Self.timeLimit : -.infinity
        outcome = time.isFinite ? .pending : .failed
        previous = anchor.flatMap { $0.faceCount == 1 && $0.timestamp <= time ? $0 : nil }
        lastTimestamp = -.infinity
        baseline = []
        baselineEndedAt = nil
        return next
    }

    mutating func observe(_ sample: FaceSample) -> ChallengeOutcome {
        guard outcome == .pending, let direction else { return outcome }
        let time = sample.timestamp
        guard time.isFinite, time >= startedAt, time > lastTimestamp else { return fail() }
        lastTimestamp = time
        guard time <= deadline else { return fail() }
        guard sample.faceCount <= 1 else { return fail() }
        // Missing face or pose: wait (the deadline still runs), but keep continuity
        // checks anchored to the last real observation.
        guard sample.faceCount == 1, let yawRadians = sample.yaw, let pitchRadians = sample.pitch else { return outcome }
        if let previous, !FaceContinuity.isPlausible(from: previous, to: sample) { return fail() }
        previous = sample
        let yaw = Self.degrees(yawRadians), pitch = Self.degrees(pitchRadians)

        guard baseline.count >= Self.baselineFrames else {
            if abs(yaw) <= Self.frontalDegrees, abs(pitch) <= Self.frontalDegrees {
                baseline.append((yaw, pitch))
                if baseline.count == Self.baselineFrames { baselineEndedAt = time }
            } else {
                baseline = []   // baseline frames must be consecutive
            }
            return outcome
        }
        let reference = (yaw: baseline.map(\.yaw).reduce(0, +) / Float(baseline.count),
                         pitch: baseline.map(\.pitch).reduce(0, +) / Float(baseline.count))
        let moved = Self.displacement(toward: direction, yaw: yaw - reference.yaw, pitch: pitch - reference.pitch)
        // Wrong way or a big sideways swing is not a response to the prompt.
        if moved.along <= -Self.requiredDegrees || abs(moved.across) >= Self.requiredDegrees { return fail() }
        if moved.along >= Self.requiredDegrees {
            guard let baselineEndedAt, time - baselineEndedAt >= Self.minimumMovementTime else { return fail() }
            outcome = .passed
        }
        return outcome
    }

    private mutating func fail() -> ChallengeOutcome {
        outcome = .failed
        return outcome
    }

    static func degrees(_ radians: Float) -> Float { radians * 180 / .pi }
}
