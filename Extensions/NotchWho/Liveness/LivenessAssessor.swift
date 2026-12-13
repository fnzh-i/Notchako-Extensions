import CoreGraphics
import Foundation

/// Frame-to-frame plausibility of one tracked face. Real heads move continuously;
/// swapping a printed photo or a phone screen usually makes the box jump, resize or
/// the pose flip between consecutive frames. Thresholds are defensive bounds, not
/// measured anti-spoofing parameters.
enum FaceContinuity {
    /// A longer gap without a face is treated as a possible swap.
    static let maximumGap: TimeInterval = 0.75
    /// Normalised box-centre travel allowed per second, capped per step.
    static let maximumCentreSpeed: CGFloat = 1.0
    static let minimumCentreStep: CGFloat = 0.08
    static let maximumCentreStep: CGFloat = 0.25
    /// Consecutive box width ratio must stay within 1/x…x.
    static let maximumScaleStep: CGFloat = 1.33
    static let maximumAngularSpeed: Float = 240   // degrees per second

    static func isPlausible(from a: FaceSample, to b: FaceSample) -> Bool {
        let dt = b.timestamp - a.timestamp
        guard dt.isFinite, dt > 0, dt <= maximumGap else { return false }
        let boxes = [a.boundingBox, b.boundingBox]
        guard boxes.allSatisfy({ !$0.isNull && !$0.isInfinite && $0.width > 0 && $0.height > 0
                                 && $0.midX.isFinite && $0.midY.isFinite }) else { return false }
        let travel = hypot(b.boundingBox.midX - a.boundingBox.midX, b.boundingBox.midY - a.boundingBox.midY)
        let allowed = min(maximumCentreStep, max(minimumCentreStep, maximumCentreSpeed * CGFloat(dt)))
        guard travel <= allowed else { return false }
        let scale = b.boundingBox.width / a.boundingBox.width
        guard scale <= maximumScaleStep, scale >= 1 / maximumScaleStep else { return false }
        let step = Float(max(dt, 1.0 / 30))
        for (from, to) in [(a.yaw, b.yaw), (a.pitch, b.pitch), (a.roll, b.roll)] {
            guard let from, let to else { continue }
            guard from.isFinite, to.isFinite else { return false }
            if abs(ChallengeManager.degrees(to - from)) / step > maximumAngularSpeed { return false }
        }
        return true
    }
}

/// Combines the passive liveness model, the active challenge and temporal consistency.
/// Liveness is never optional for verification, and head movement or blinking alone
/// never suffices: every frame must also pass the calibrated passive model.
struct LivenessAssessor {
    enum Verdict: Equatable { case live, notLive, insufficientEvidence }

    static let minimumFrames = 3

    /// From the reviewed calibration for the exact liveness model.
    let livenessThreshold: Float
    /// Consecutive frames of one person must stay at least this similar (calibrated match threshold).
    let consistencyThreshold: Float
    let matcher: any FaceMatchingProvider

    /// Evidence must already be validated (session, ordering, dimensions) by the caller.
    func assess(_ evidence: [VerificationPolicy.Evidence], challenge: ChallengeOutcome) -> Verdict {
        guard livenessThreshold.isFinite, livenessThreshold > 0, livenessThreshold <= 1,
              consistencyThreshold.isFinite, consistencyThreshold > 0, consistencyThreshold <= 1 else { return .notLive }
        switch challenge {
        case .failed: return .notLive
        case .pending: return .insufficientEvidence
        case .passed: break
        }
        guard evidence.count >= Self.minimumFrames else { return .insufficientEvidence }

        let scores = evidence.map(\.livenessScore)
        guard scores.allSatisfy({ $0.isFinite && $0 >= livenessThreshold && $0 <= 1 }),
              Self.median(scores) >= livenessThreshold else { return .notLive }

        for (previous, next) in zip(evidence, evidence.dropFirst()) {
            guard FaceContinuity.isPlausible(from: previous.sample, to: next.sample) else { return .notLive }
            let similarity = matcher.similarity(previous.embedding, next.embedding)
            guard similarity.isFinite, similarity >= consistencyThreshold else { return .notLive }
        }
        return .live
    }

    /// Lower median: the conservative choice for an even count.
    static func median(_ values: [Float]) -> Float {
        guard !values.isEmpty else { return -.infinity }
        return values.sorted()[(values.count - 1) / 2]
    }
}
