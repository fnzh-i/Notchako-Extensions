import Foundation
import CoreGraphics
import CoreVideo
import Testing
@testable import NotchWhoEngine

@Suite struct VerificationPolicyTests {
    private let sessionID = UUID()
    private static let digest = String(repeating: "12", count: 32)
    private static let calibration = ModelCalibration(
        calibrationID: "calibration-v1",
        embeddingModel: ModelVersion(identifier: "recognition-v1", version: "1", sha256: digest),
        livenessModel: ModelVersion(identifier: "liveness-v1", version: "1", sha256: digest),
        matcherID: "cosine-v1", matchThreshold: 0.6, livenessThreshold: 0.8)
    private let vector: [Float] = [1] + Array(repeating: 0, count: 63)
    private var template: BiometricTemplate {
        try! BiometricTemplate(calibration: Self.calibration, embeddings: Array(repeating: vector, count: 3))
    }

    /// Unit vector at `similarity` (cosine) to the enrolled vector.
    private func near(_ similarity: Float) -> [Float] {
        [similarity, (1 - similarity * similarity).squareRoot()] + Array(repeating: 0, count: 62)
    }

    private func policy(calibration: ModelCalibration = calibration, matcher: any FaceMatchingProvider = LivenessTestMatcher(),
                        session: UUID? = nil) -> VerificationPolicy {
        VerificationPolicy(calibration: calibration, matcher: matcher, sessionID: session ?? sessionID, startedAt: 0)
    }

    private func evidence(_ embeddings: [[Float]]? = nil, live: Float = 0.99, faces: Int = 1,
                          times: [TimeInterval] = [0.1, 0.35, 0.6]) -> [VerificationPolicy.Evidence] {
        times.enumerated().map { index, time in
            .init(sessionID: sessionID, embedding: embeddings?[index] ?? vector, livenessScore: live, timestamp: time,
                  sample: FaceSample(timestamp: time, faceCount: faces, boundingBox: CGRect(x: 0.4, y: 0.4, width: 0.2, height: 0.2),
                                     yaw: 0, pitch: 0, roll: 0, captureQuality: 0.8, luminance: 0.5, sharpness: 0.5))
        }
    }

    private func decide(_ frames: [VerificationPolicy.Evidence]? = nil, using policy: VerificationPolicy? = nil,
                        template: BiometricTemplate? = nil, challenge: ChallengeOutcome = .passed,
                        at time: TimeInterval = 1) -> VerificationPolicy.Decision {
        (policy ?? self.policy()).decide(template: template ?? self.template, evidence: frames ?? evidence(),
                                         challenge: challenge, evaluatedAt: time)
    }

    @Test func matchesOnlyWithLiveConsistentSimilarEvidence() {
        #expect(decide() == .match)
        #expect(decide(evidence([near(0.9), near(0.85), near(0.8)])) == .match)
    }

    @Test func cleanNegativeIsNoMatch() {
        let stranger: [Float] = [0, 1] + Array(repeating: 0, count: 62)
        #expect(decide(evidence(Array(repeating: stranger, count: 3))) == .noMatch)
        // Minority above threshold is not enough…
        let five: [TimeInterval] = [0.1, 0.3, 0.5, 0.7, 0.9]
        #expect(decide(evidence([near(0.9), near(0.9), near(0.5), near(0.5), near(0.5)], times: five)) == .noMatch)
        // …a majority with a median above threshold is.
        #expect(decide(evidence([near(0.9), near(0.9), near(0.9), near(0.5), near(0.5)], times: five)) == .match)
    }

    @Test func tooLittleEvidenceIsInsufficient() {
        #expect(decide(evidence(times: [0.1, 0.35])) == .insufficientEvidence)
        #expect(decide(evidence(times: [0.1, 0.2, 0.3])) == .insufficientEvidence, "Spread below 0.4 s")
        #expect(decide(challenge: .pending) == .insufficientEvidence)
    }

    @Test func livenessIsMandatory() {
        #expect(decide(evidence(live: 0.79)) == .nativeFallback)
        #expect(decide(challenge: .failed) == .nativeFallback)
        // A different identity appearing mid-session is treated as a presentation attack.
        let stranger: [Float] = [0, 1] + Array(repeating: 0, count: 62)
        #expect(decide(evidence([vector, stranger, vector])) == .nativeFallback)
    }

    @Test func calibrationMustBindTemplateAndMatcher() throws {
        let other = ModelCalibration(calibrationID: "calibration-v2", embeddingModel: Self.calibration.embeddingModel,
                                     livenessModel: Self.calibration.livenessModel, matcherID: "cosine-v1",
                                     matchThreshold: 0.6, livenessThreshold: 0.8)
        #expect(decide(using: policy(calibration: other)) == .nativeFallback)
        struct OtherMatcher: FaceMatchingProvider {
            let identifier = "euclid-v1"
            func similarity(_ a: [Float], _ b: [Float]) -> Float { 1 }
        }
        #expect(decide(using: policy(matcher: OtherMatcher())) == .nativeFallback)
        for (match, live) in [(Float.nan, Float(0.8)), (0, 0.8), (1.1, 0.8), (0.6, .infinity), (0.6, 0)] {
            let bad = ModelCalibration(calibrationID: "calibration-v1", embeddingModel: Self.calibration.embeddingModel,
                                       livenessModel: Self.calibration.livenessModel, matcherID: "cosine-v1",
                                       matchThreshold: match, livenessThreshold: live)
            let bound = try BiometricTemplate(calibration: bad, embeddings: Array(repeating: vector, count: 3))
            #expect(decide(using: policy(calibration: bad), template: bound) == .nativeFallback)
        }
    }

    @Test func staleReplayedCrossSessionAndFutureEvidenceFailClosed() {
        #expect(decide(using: policy(session: UUID())) == .nativeFallback)
        #expect(decide(at: VerificationPolicy.sessionWindow + 0.1) == .nativeFallback)
        #expect(decide(at: 0.5) == .nativeFallback, "Evidence after evaluation time")
        #expect(decide(at: -.infinity) == .nativeFallback)
        #expect(decide(evidence(times: [0.1, 0.1, 0.6])) == .nativeFallback)
        #expect(decide(evidence(times: [0.6, 0.35, 0.1])) == .nativeFallback)
        var mismatched = evidence()
        let first = mismatched[0]
        mismatched[0] = .init(sessionID: sessionID, embedding: first.embedding, livenessScore: first.livenessScore,
                              timestamp: 0.05, sample: first.sample)
        #expect(decide(mismatched) == .nativeFallback, "Timestamp disagrees with its sample")
        let many = (0..<13).map { 0.1 + Double($0) * 0.25 }
        #expect(decide(evidence(Array(repeating: vector, count: 13), times: many), at: 3.5) == .nativeFallback)
    }

    @Test func multipleFacesFailClosed() {
        #expect(decide(evidence(faces: 2)) == .nativeFallback)
        #expect(decide(evidence(faces: 0)) == .nativeFallback)
    }

    @Test func rejectsNonFiniteUnnormalizedAndMismatchedVectors() {
        let invalid: [[Float]] = [[], Array(repeating: 0, count: 64), [.nan] + Array(repeating: 0, count: 63),
                                  [.infinity] + Array(repeating: 0, count: 63), [2] + Array(repeating: 0, count: 63),
                                  [1] + Array(repeating: 0, count: 64)]
        for candidate in invalid {
            #expect(decide(evidence(Array(repeating: candidate, count: 3))) == .nativeFallback)
        }
        #expect(decide(evidence(live: .nan)) == .nativeFallback)
        #expect(decide(evidence(live: 1.5)) == .nativeFallback)
    }

    @Test func unavailableProvidersNeverReturnSyntheticIdentityEvidence() throws {
        #expect(!UnavailableEmbeddingProvider().isValidated)
        #expect(!UnavailableLivenessProvider().isValidated)
        var buffer: CVPixelBuffer?
        let status = CVPixelBufferCreate(kCFAllocatorDefault, 16, 16, kCVPixelFormatType_32BGRA, nil, &buffer)
        #expect(status == kCVReturnSuccess)
        let image = try #require(buffer)
        #expect(throws: ModelAvailabilityError.self) { try UnavailableEmbeddingProvider().embedding(for: image) }
        #expect(throws: ModelAvailabilityError.self) { try UnavailableLivenessProvider().score(for: image, timestamp: 1) }
    }

    @Test func cooldownBoundsRetries() {
        var limiter = AttemptLimiter()
        #expect(limiter.begin(at: 0))
        limiter.failed(at: 0)
        #expect(!limiter.begin(at: 1))
        #expect(limiter.begin(at: 2))
        limiter.failed(at: 2)
        limiter.failed(at: 4)
        #expect(!limiter.begin(at: 33))
        #expect(limiter.begin(at: 34))
        #expect(!limiter.begin(at: .nan))
        limiter.succeeded()
        #expect(limiter.failures == 0)
        #expect(limiter.begin(at: 35))
    }
}
