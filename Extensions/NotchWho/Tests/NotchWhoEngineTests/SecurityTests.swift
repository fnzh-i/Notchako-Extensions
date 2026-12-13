import Foundation
import LocalAuthentication
import Testing
@testable import NotchWhoEngine

struct SecurityTests {
    private static let digest = String(repeating: "ab", count: 32)
    private static let embedding = ModelVersion(identifier: "recognizer-v1", version: "1.0", sha256: digest)
    private static let liveness = ModelVersion(identifier: "pad-v1", version: "1.0", sha256: digest)
    private var vector: [Float] { [Float](repeating: 0.125, count: 64) }

    private func template(vectors: [[Float]]? = nil, version: Int = BiometricTemplate.currentSchemaVersion,
                          embedding: ModelVersion = embedding, calibrationID: String = "validation-v1",
                          matcherID: String = "cosine-v1", observations: Int? = nil) throws -> BiometricTemplate {
        try BiometricTemplate(schemaVersion: version, embeddingModel: embedding, livenessModel: Self.liveness,
                              calibrationID: calibrationID, matcherID: matcherID,
                              embeddings: vectors ?? Array(repeating: vector, count: 3), observationCount: observations,
                              createdAt: Date(timeIntervalSince1970: 1_800_000_000))
    }

    @Test func numericalTemplateRoundTripsWithoutImages() throws {
        let value = try template(observations: 20)
        #expect(try BiometricTemplate.decode(value.encoded()) == value)
        #expect(value.observationCount == 20)
        #expect(value.dimension == 64)
        let keys = try #require(JSONSerialization.jsonObject(with: value.encoded()) as? [String: Any]).keys
        #expect(Set(keys) == ["schemaVersion", "profileID", "embeddingModel", "livenessModel", "calibrationID",
                              "matcherID", "embeddings", "observationCount", "createdAt"])
    }

    @Test func bindsToExactCalibration() throws {
        let calibration = ModelCalibration(calibrationID: "validation-v1", embeddingModel: Self.embedding,
                                           livenessModel: Self.liveness, matcherID: "cosine-v1",
                                           matchThreshold: 0.6, livenessThreshold: 0.8)
        let value = try BiometricTemplate(calibration: calibration, embeddings: Array(repeating: vector, count: 3))
        #expect(value.isBound(to: calibration))
        let otherHash = ModelVersion(identifier: "recognizer-v1", version: "1.0", sha256: String(repeating: "cd", count: 32))
        #expect(!(try template(embedding: otherHash)).isBound(to: calibration))
        #expect(!(try template(calibrationID: "validation-v2")).isBound(to: calibration))
        #expect(!(try template(matcherID: "other")).isBound(to: calibration))
    }

    @Test func rejectsUnsupportedSchemaAndUnboundedIdentifiers() {
        #expect(throws: TemplateValidationError.schema) { try template(version: 1) }
        #expect(throws: TemplateValidationError.schema) { try template(version: 3) }
        for bad in [ModelVersion(identifier: "", version: "1", sha256: Self.digest),
                    ModelVersion(identifier: "../secret", version: "1", sha256: Self.digest),
                    ModelVersion(identifier: String(repeating: "x", count: 97), version: "1", sha256: Self.digest),
                    ModelVersion(identifier: "ok", version: "1 0", sha256: Self.digest),
                    ModelVersion(identifier: "ok", version: "1", sha256: Self.digest.uppercased()),
                    ModelVersion(identifier: "ok", version: "1", sha256: "abc")] {
            #expect(throws: TemplateValidationError.modelIdentifier) { try template(embedding: bad) }
        }
        #expect(throws: TemplateValidationError.modelIdentifier) { try template(calibrationID: "a/b") }
        #expect(throws: TemplateValidationError.modelIdentifier) { try template(matcherID: "") }
    }

    @Test func rejectsBadCountsAndDimensions() throws {
        #expect(throws: TemplateValidationError.dimensions) { try template(vectors: [vector, vector]) }
        #expect(throws: TemplateValidationError.dimensions) {
            try template(vectors: [vector, vector, Array(repeating: 0.125, count: 65)])
        }
        #expect(throws: TemplateValidationError.dimensions) { try template(vectors: Array(repeating: vector, count: 13)) }
        let small: [Float] = [1] + Array(repeating: 0, count: 62)
        #expect(throws: TemplateValidationError.dimensions) { try template(vectors: Array(repeating: small, count: 3)) }
        let huge: [Float] = [1] + Array(repeating: 0, count: 1024)
        #expect(throws: TemplateValidationError.dimensions) { try template(vectors: Array(repeating: huge, count: 3)) }
        let largest: [Float] = [1] + Array(repeating: 0, count: 1023)
        #expect(try template(vectors: Array(repeating: largest, count: 12)).dimension == 1024)
    }

    @Test func rejectsImplausibleObservationCounts() {
        #expect(throws: TemplateValidationError.observations) { try template(observations: 2) }
        #expect(throws: TemplateValidationError.observations) { try template(observations: 1_001) }
    }

    @Test func rejectsNonFiniteAndNonNormalizedEmbeddings() {
        var nan = vector
        nan[0] = .nan
        #expect(throws: TemplateValidationError.nonFinite) { try template(vectors: [vector, nan, vector]) }
        nan[0] = .infinity
        #expect(throws: TemplateValidationError.nonFinite) { try template(vectors: [vector, nan, vector]) }
        #expect(throws: TemplateValidationError.notNormalized) {
            try template(vectors: Array(repeating: Array(repeating: Float.zero, count: 64), count: 3))
        }
        #expect(throws: TemplateValidationError.notNormalized) {
            try template(vectors: Array(repeating: vector.map { $0 * 2 }, count: 3))
        }
    }

    @Test func decoderRevalidatesUntrustedData() throws {
        let data = try template().encoded()
        var object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        object["schemaVersion"] = 999
        #expect(throws: TemplateValidationError.schema) {
            try BiometricTemplate.decode(JSONSerialization.data(withJSONObject: object))
        }
        object["schemaVersion"] = BiometricTemplate.currentSchemaVersion
        object["embeddings"] = [[Float]](repeating: [Float](repeating: 0, count: 64), count: 3)
        #expect(throws: TemplateValidationError.notNormalized) {
            try BiometricTemplate.decode(JSONSerialization.data(withJSONObject: object))
        }
        object.removeValue(forKey: "embeddings")
        #expect(throws: DecodingError.self) { try BiometricTemplate.decode(JSONSerialization.data(withJSONObject: object)) }
    }

    @Test func rejectsOversizedPayloadBeforeDecoding() {
        let data = Data(repeating: 0x20, count: BiometricTemplate.maximumEncodedBytes + 1)
        #expect(throws: TemplateValidationError.payloadTooLarge) { try BiometricTemplate.decode(data) }
    }

    @Test func rejectsInvalidCreationTime() {
        for date in [Date(timeIntervalSince1970: -1), Date(timeIntervalSince1970: .infinity)] {
            #expect(throws: TemplateValidationError.timestamp) {
                try BiometricTemplate(embeddingModel: Self.embedding, livenessModel: Self.liveness,
                                      calibrationID: "calibration", matcherID: "cosine-v1",
                                      embeddings: Array(repeating: vector, count: 3), createdAt: date)
            }
        }
    }

    @Test @MainActor func cancelledNativeRequestNeverPrompts() async {
        let authenticator = NativeAuthenticator()
        let request = Task { @MainActor in
            withUnsafeCurrentTask { $0?.cancel() }
            try await authenticator.authenticate(reason: "Test cancellation")
        }
        do {
            try await request.value
            Issue.record("A cancelled task must never authorize an operation.")
        } catch is CancellationError {
            // Cancellation is checked before LAContext policy availability/prompt.
        } catch {
            Issue.record("Expected cancellation before any native authentication work.")
        }
        authenticator.invalidate()
        authenticator.invalidate()
    }

    @Test @MainActor func emptyAuthenticationReasonFailsBeforePrompt() async {
        let authenticator = NativeAuthenticator()
        do {
            try await authenticator.authenticate(reason: " \n ")
            Issue.record("An empty authentication reason must not reach LocalAuthentication.")
        } catch NativeAuthenticationError.invalidReason {
        } catch {
            Issue.record("Expected invalid reason before any native authentication work.")
        }
    }

    @Test @MainActor func invalidationCancelsPendingAuthorizationAndIgnoresLateSuccess() async {
        let fake = PendingAuthenticationContext()
        let authenticator = NativeAuthenticator(contextFactory: { fake })
        var protectedOperationRan = false
        let request = Task { @MainActor in
            try await authenticator.withAuthorization(reason: "Test pending cancellation") { _ in
                protectedOperationRan = true
            }
        }
        while fake.reply == nil { await Task.yield() }
        authenticator.invalidate()
        fake.reply?(true, nil)
        do {
            try await request.value
            Issue.record("Invalidated authorization must throw.")
        } catch is CancellationError {
        } catch {
            Issue.record("Expected cancellation.")
        }
        #expect(!protectedOperationRan)
        #expect(fake.wasInvalidated)
    }

    @Test @MainActor func taskCancellationDiscardsNativeReply() async {
        let fake = PendingAuthenticationContext()
        let authenticator = NativeAuthenticator(contextFactory: { fake })
        let request = Task { @MainActor in try await authenticator.authenticate(reason: "Test task cancellation") }
        while fake.reply == nil { await Task.yield() }
        request.cancel()
        do {
            try await request.value
            Issue.record("Cancelled authorization must throw.")
        } catch is CancellationError {
        } catch {
            Issue.record("Expected cancellation.")
        }
        fake.reply?(true, nil)
        #expect(fake.wasInvalidated)
    }
}

/// No OS prompt is displayed; only the public initializer uses real contexts.
private final class PendingAuthenticationContext: LAContext, @unchecked Sendable {
    var reply: (@Sendable (Bool, Error?) -> Void)?
    var wasInvalidated = false

    override func canEvaluatePolicy(_ policy: LAPolicy, error: NSErrorPointer) -> Bool { true }
    override func evaluatePolicy(_ policy: LAPolicy, localizedReason: String,
                                 reply: @escaping @Sendable (Bool, Error?) -> Void) {
        self.reply = reply
    }
    override func invalidate() { wasInvalidated = true }
}
