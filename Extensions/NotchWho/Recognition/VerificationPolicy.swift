import Foundation
import CoreVideo

/// Providers remain unavailable until licensed artifacts and validation exist.
/// Capture quality and face landmarks are deliberately excluded from identity evidence.
public protocol FaceEmbeddingProvider: Sendable {
    var modelID: String { get }
    var isValidated: Bool { get }
    func embedding(for alignedFace: CVPixelBuffer) throws -> [Float]
}

public protocol LivenessProvider: Sendable {
    var modelID: String { get }
    var isValidated: Bool { get }
    func score(for face: CVPixelBuffer, timestamp: TimeInterval) throws -> Float
}

public enum ModelAvailabilityError: Error { case validatedModelUnavailable }

public struct UnavailableEmbeddingProvider: FaceEmbeddingProvider {
    public let modelID = "unavailable"
    public let isValidated = false
    public init() {}
    public func embedding(for alignedFace: CVPixelBuffer) throws -> [Float] { throw ModelAvailabilityError.validatedModelUnavailable }
}

public struct UnavailableLivenessProvider: LivenessProvider {
    public let modelID = "unavailable"
    public let isValidated = false
    public init() {}
    public func score(for face: CVPixelBuffer, timestamp: TimeInterval) throws -> Float { throw ModelAvailabilityError.validatedModelUnavailable }
}

/// Decides one verification session from validated evidence. A `.match` is an
/// in-app, informational result only: it never unlocks macOS, never authorizes an
/// OS-level action and is never presented as Face ID. Every missing, invalid or
/// ambiguous input fails closed to native authentication.
struct VerificationPolicy {
    struct Evidence {
        let sessionID: UUID
        let embedding: [Float]
        let livenessScore: Float
        let timestamp: TimeInterval
        let sample: FaceSample
    }

    enum Decision: Equatable { case match, noMatch, insufficientEvidence, nativeFallback }

    /// One attempt: verification timeout plus the challenge hard stop (5 s + 3.5 s).
    static let sessionWindow = NotchWhoConfiguration.standard.verifyTimeout + NotchWhoConfiguration.standard.challengeTimeout
    static let minimumSpread: TimeInterval = 0.4
    static let maximumFrames = 12

    let calibration: ModelCalibration
    let matcher: any FaceMatchingProvider
    let sessionID: UUID
    let startedAt: TimeInterval

    init(calibration: ModelCalibration, matcher: any FaceMatchingProvider, sessionID: UUID, startedAt: TimeInterval) {
        self.calibration = calibration
        self.matcher = matcher
        self.sessionID = sessionID
        self.startedAt = startedAt
    }

    func decide(template: BiometricTemplate, evidence: [Evidence], challenge: ChallengeOutcome,
                evaluatedAt: TimeInterval) -> Decision {
        // Configuration: thresholds come from a reviewed calibration bound to the template's models.
        let match = calibration.matchThreshold, live = calibration.livenessThreshold
        guard match.isFinite, match > 0, match <= 1, live.isFinite, live > 0, live <= 1,
              matcher.identifier == calibration.matcherID, template.isBound(to: calibration),
              template.embeddings.allSatisfy(BiometricTemplate.isUnitNorm),
              startedAt.isFinite, startedAt >= 0, evaluatedAt.isFinite, evaluatedAt >= startedAt,
              evaluatedAt - startedAt <= Self.sessionWindow, evidence.count <= Self.maximumFrames
        else { return .nativeFallback }

        // Evidence: this session, inside the window, strictly ordered, one face, well-formed.
        var previous = -TimeInterval.infinity
        for frame in evidence {
            guard frame.sessionID == sessionID, frame.timestamp.isFinite, frame.timestamp == frame.sample.timestamp,
                  frame.timestamp >= startedAt, frame.timestamp <= evaluatedAt, frame.timestamp > previous,
                  frame.sample.faceCount == 1, frame.embedding.count == template.dimension,
                  BiometricTemplate.isUnitNorm(frame.embedding),
                  frame.livenessScore.isFinite, (0...1).contains(frame.livenessScore)
            else { return .nativeFallback }
            previous = frame.timestamp
        }
        guard evidence.count >= LivenessAssessor.minimumFrames, let first = evidence.first, let last = evidence.last,
              last.timestamp - first.timestamp >= Self.minimumSpread else { return .insufficientEvidence }

        // Liveness is mandatory: passive scores on every frame, the challenge and temporal consistency.
        let assessor = LivenessAssessor(livenessThreshold: live, consistencyThreshold: match, matcher: matcher)
        switch assessor.assess(evidence, challenge: challenge) {
        case .notLive: return .nativeFallback
        case .insufficientEvidence: return .insufficientEvidence
        case .live: break
        }

        // Identity: best similarity against the enrolled set, majority and median above threshold.
        var similarities: [Float] = []
        for frame in evidence {
            guard let best = template.embeddings.map({ matcher.similarity($0, frame.embedding) }).max(),
                  best.isFinite else { return .nativeFallback }
            similarities.append(best)
        }
        let passing = similarities.filter { $0 >= match }.count
        return passing * 2 > similarities.count && LivenessAssessor.median(similarities) >= match ? .match : .noMatch
    }
}

/// Monotonic time makes wall-clock changes irrelevant to the retry budget.
struct AttemptLimiter {
    private(set) var failures = 0
    private(set) var blockedUntil: TimeInterval = 0
    func begin(at time: TimeInterval) -> Bool {
        guard time.isFinite, time >= blockedUntil else { return false }
        return true
    }
    mutating func failed(at time: TimeInterval) {
        guard time.isFinite else { return }
        failures += 1
        blockedUntil = time + (failures >= 3 ? 30 : 2)
    }
    mutating func succeeded() { failures = 0; blockedUntil = 0 }
}
