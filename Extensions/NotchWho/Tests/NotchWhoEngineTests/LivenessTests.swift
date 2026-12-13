import CoreGraphics
import Foundation
import NotchWhoContract
import Testing
@testable import NotchWhoEngine

/// Dot product of unit vectors. Test-only stand-in for the production matcher.
struct LivenessTestMatcher: FaceMatchingProvider {
    let identifier = "cosine-v1"
    func similarity(_ a: [Float], _ b: [Float]) -> Float {
        a.count == b.count ? zip(a, b).reduce(0) { $0 + $1.0 * $1.1 } : -1
    }
}

private func radians(_ degrees: Float) -> Float { degrees * .pi / 180 }

private func face(_ time: TimeInterval, yaw: Float = 0, pitch: Float = 0, x: CGFloat = 0.4,
                  width: CGFloat = 0.2, faces: Int = 1, pose: Bool = true) -> FaceSample {
    FaceSample(timestamp: time, faceCount: faces, boundingBox: CGRect(x: x, y: 0.4, width: width, height: width),
               yaw: pose ? radians(yaw) : nil, pitch: pose ? radians(pitch) : nil, roll: pose ? 0 : nil,
               captureQuality: 0.8, luminance: 0.5, sharpness: 0.5)
}

@Suite struct LivenessTests {
    private func challenge(_ direction: LookDirection) -> ChallengeManager {
        var manager = ChallengeManager(choose: { _ in direction })
        #expect(manager.begin(at: 0) == direction)
        return manager
    }

    /// Two frontal baseline frames (baseline ends at 0.2 s).
    private func withBaseline(_ direction: LookDirection) -> ChallengeManager {
        var manager = challenge(direction)
        #expect(manager.observe(face(0.1)) == .pending)
        #expect(manager.observe(face(0.2)) == .pending)
        return manager
    }

    // MARK: ChallengeManager

    @Test func neverRepeatsTheLastDirection() {
        var manager = ChallengeManager(choose: { $0[0] })
        var previous = manager.begin(at: 0)
        for step in 1...20 {
            let next = manager.begin(at: TimeInterval(step))
            #expect(next != previous)
            previous = next
        }
        var random = ChallengeManager()
        previous = random.begin(at: 0)
        for step in 1...100 {
            let next = random.begin(at: TimeInterval(step))
            #expect(next != previous)
            previous = next
        }
        #expect(random.deadline == 100 + ChallengeManager.timeLimit)
    }

    @Test(arguments: [(LookDirection.right, Float(14), Float(0)), (.left, -14, 0), (.up, 0, -14), (.down, 0, 14)])
    func passesOnSmoothMovementInRequestedDirection(direction: LookDirection, yaw: Float, pitch: Float) {
        var manager = withBaseline(direction)
        #expect(manager.observe(face(0.3, yaw: yaw / 2, pitch: pitch / 2)) == .pending)
        #expect(manager.observe(face(0.4, yaw: yaw, pitch: pitch)) == .passed)
        #expect(manager.observe(face(0.5, x: 0.9)) == .passed, "Outcome is final")
    }

    @Test func failsOnWrongDirectionOrSidewaysSwing() {
        var wrong = withBaseline(.right)
        #expect(wrong.observe(face(0.3, yaw: -7)) == .pending)
        #expect(wrong.observe(face(0.4, yaw: -13)) == .failed)
        var sideways = withBaseline(.right)
        #expect(sideways.observe(face(0.3, pitch: 7)) == .pending)
        #expect(sideways.observe(face(0.4, pitch: 13)) == .failed)
    }

    @Test func timesOutWithoutResponse() {
        var manager = withBaseline(.left)
        var time = 0.3
        while time <= ChallengeManager.timeLimit {
            #expect(manager.observe(face(time, yaw: -3)) == .pending)
            time += 0.25
        }
        #expect(manager.observe(face(ChallengeManager.timeLimit + 0.05, yaw: -3)) == .failed)
    }

    @Test func requiresAFrontalBaselineFirst() {
        var manager = challenge(.right)
        // Already turned: a photo held at an angle never establishes a baseline.
        for step in 1...5 { #expect(manager.observe(face(Double(step) * 0.1, yaw: 15)) == .pending) }
        #expect(manager.observe(face(3.2, yaw: 15)) == .failed)
    }

    @Test func rejectsTeleportingBoxAndInstantPoseFlips() {
        var teleport = withBaseline(.right)
        #expect(teleport.observe(face(0.3, yaw: 6, x: 0.75)) == .failed)
        var resized = withBaseline(.right)
        #expect(resized.observe(face(0.3, yaw: 6, width: 0.35)) == .failed)
        var flip = withBaseline(.right)
        #expect(flip.observe(face(0.233, yaw: 30)) == .failed)
        var tooQuick = withBaseline(.right)
        #expect(tooQuick.observe(face(0.3, yaw: 13)) == .failed, "Target reached one frame after baseline")
        var gap = withBaseline(.right)
        #expect(gap.observe(face(1.2, yaw: 13)) == .failed, "Face vanished long enough to swap")
    }

    @Test func rejectsExtraFacesTimeTravelAndUnstartedChallenges() {
        var crowd = withBaseline(.up)
        #expect(crowd.observe(face(0.3, faces: 2)) == .failed)
        var rewind = withBaseline(.up)
        #expect(rewind.observe(face(0.2)) == .failed)
        var unstarted = ChallengeManager()
        #expect(unstarted.observe(face(0.1)) == .failed)
        var invalid = ChallengeManager(choose: { $0[0] })
        _ = invalid.begin(at: .nan)
        #expect(invalid.observe(face(0.1)) == .failed)
    }

    @Test func framesWithoutFaceOrPoseOnlyWait() {
        var manager = withBaseline(.down)
        #expect(manager.observe(face(0.3, faces: 0)) == .pending)
        #expect(manager.observe(face(0.4, pose: false)) == .pending)
        #expect(manager.observe(face(0.5, pitch: 7)) == .pending)
        #expect(manager.observe(face(0.6, pitch: 13)) == .passed)
    }

    // MARK: LivenessAssessor

    private let unit: [Float] = [1] + Array(repeating: 0, count: 63)
    private let other: [Float] = [0, 1] + Array(repeating: 0, count: 62)
    private let session = UUID()

    private func evidence(scores: [Float] = [0.95, 0.9, 0.97], embeddings: [[Float]]? = nil,
                          xs: [CGFloat]? = nil) -> [VerificationPolicy.Evidence] {
        scores.indices.map { index in
            let time = 0.1 + Double(index) * 0.25
            return .init(sessionID: session, embedding: embeddings?[index] ?? unit, livenessScore: scores[index],
                         timestamp: time, sample: face(time, x: xs?[index] ?? 0.4))
        }
    }

    private let assessor = LivenessAssessor(livenessThreshold: 0.8, consistencyThreshold: 0.6, matcher: LivenessTestMatcher())

    @Test func liveRequiresScoresChallengeAndConsistency() {
        #expect(assessor.assess(evidence(), challenge: .passed) == .live)
        #expect(assessor.assess(evidence(scores: [0.95, 0.79, 0.97]), challenge: .passed) == .notLive)
        #expect(assessor.assess(evidence(scores: [0.95, .nan, 0.97]), challenge: .passed) == .notLive)
        #expect(assessor.assess(evidence(scores: [0.95, 1.2, 0.97]), challenge: .passed) == .notLive)
        #expect(assessor.assess(evidence(), challenge: .failed) == .notLive)
        #expect(assessor.assess(evidence(), challenge: .pending) == .insufficientEvidence)
        #expect(assessor.assess(evidence(scores: [0.95, 0.95]), challenge: .passed) == .insufficientEvidence)
    }

    @Test func movementAloneNeverSuffices() {
        // Challenge passed, but the passive model says "not live" on every frame.
        #expect(assessor.assess(evidence(scores: [0.2, 0.3, 0.1]), challenge: .passed) == .notLive)
    }

    @Test func identitySwapOrBoxJumpMidSessionIsNotLive() {
        #expect(assessor.assess(evidence(embeddings: [unit, other, unit]), challenge: .passed) == .notLive)
        #expect(assessor.assess(evidence(xs: [0.4, 0.8, 0.8]), challenge: .passed) == .notLive)
    }

    @Test func invalidThresholdsFailClosed() {
        for (live, consistency) in [(Float.nan, Float(0.6)), (0, 0.6), (0.8, 1.5), (0.8, -0.2)] {
            let bad = LivenessAssessor(livenessThreshold: live, consistencyThreshold: consistency, matcher: LivenessTestMatcher())
            #expect(bad.assess(evidence(), challenge: .passed) == .notLive)
        }
    }

    @Test func medianIsConservative() {
        #expect(LivenessAssessor.median([0.9, 0.1, 0.5, 0.7]) == 0.5)
        #expect(LivenessAssessor.median([0.3, 0.9, 0.6]) == 0.6)
        #expect(LivenessAssessor.median([]) == -.infinity)
    }
}
