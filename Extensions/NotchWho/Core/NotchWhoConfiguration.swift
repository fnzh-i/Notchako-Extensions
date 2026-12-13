import Foundation
import NotchWhoContract

/// Every tunable number of the recognition and enrollment flows, in one place.
/// These are UX and resource bounds, not biometric thresholds: match and liveness
/// thresholds only ever come from a measured `ModelCalibration`.
struct NotchWhoConfiguration: Sendable {
    // MARK: Verification session

    /// Per attempt. Each retry gets a fresh window.
    var verifyTimeout: TimeInterval = 5
    var maxAutomaticRetries = 2
    /// Usable frames (with embedding + passive liveness) before the policy is first asked.
    var minimumEvidence = 3
    /// Ask for a look-direction challenge once this much evidence is still inconclusive.
    var challengeAfterEvidence = 4
    /// Newest evidence kept per attempt (the policy accepts at most 12).
    var maximumEvidence = 12
    /// Hard stop for a challenge even if `ChallengeManager` never reports a result.
    var challengeTimeout: TimeInterval = 3.5
    /// After a passed challenge: time to collect fresh, continuous evidence for the decision.
    var confirmTimeout: TimeInterval = 2.5
    /// Consecutive too-dark frames before the notch asks for more light.
    var poorLightingFrames = 3
    /// Consecutive no-face frames before an attempt in progress falls back to "searching".
    var lostFaceFrames = 3

    // MARK: Presentation holds (one-shot timers inside an active session only)

    var recognizedHold: TimeInterval = 0.7
    var welcomeHold: TimeInterval = 1.6
    var unrecognizedHold: TimeInterval = 1.0
    var retryHold: TimeInterval = 0.8

    // MARK: Enrollment

    struct PoseStep: Equatable, Sendable {
        /// nil = look straight at the camera.
        let direction: LookDirection?
        let count: Int
    }

    static let enrollmentTargetRange = 15...25
    /// Straight views first, then slight turns. Sum is the accepted-observation target.
    var posePlan: [PoseStep] = [
        PoseStep(direction: nil, count: 8),
        PoseStep(direction: .left, count: 3), PoseStep(direction: .right, count: 3),
        PoseStep(direction: .up, count: 3), PoseStep(direction: .down, count: 3),
    ]
    var enrollmentTarget: Int { posePlan.reduce(0) { $0 + $1.count } }
    /// Whole capture stage; the camera never stays on longer than this.
    var enrollmentCaptureTimeout: TimeInterval = 45
    /// Template size after pruning (matches `BiometricTemplate.embeddingCount`).
    var templateSize = 3...12
    /// Pairs at least this similar are redundant; keep only one.
    var duplicateSimilarity: Float = 0.985
    /// Observations this far below the median similarity-to-medoid are outliers.
    var outlierMargin: Float = 0.12
    /// Head-turn bounds in degrees for guided enrollment poses (relative to frontal).
    var straightPoseDegrees: Float = 12
    var turnedPoseDegrees: ClosedRange<Float> = 6...30

    static let standard = NotchWhoConfiguration()

    /// Enrollment's verification test reports at once; no welcome animation.
    var withoutPresentationHolds: NotchWhoConfiguration {
        var copy = self
        copy.recognizedHold = 0; copy.welcomeHold = 0; copy.unrecognizedHold = 0; copy.retryHold = 0
        return copy
    }
}
