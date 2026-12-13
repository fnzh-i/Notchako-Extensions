import Foundation

/// Numerical templates only. No photographs, recordings, names or login secrets.
/// A template is bound to the exact embedding model, liveness model, calibration and
/// matcher that produced it; dimensions alone never establish compatibility.
public struct BiometricTemplate: Codable, Equatable, Sendable {
    /// Schema 1 (Keychain-only, unbound identifiers) was never written in production.
    public static let currentSchemaVersion = 2
    public static let maximumEncodedBytes = 131_072
    public static let embeddingCount = 3...12
    public static let embeddingDimensions = 64...1024
    public static let maximumObservations = 1_000

    public let schemaVersion: Int
    /// Random per-enrollment identifier; not derived from the person.
    public let profileID: UUID
    public let embeddingModel: ModelVersion
    public let livenessModel: ModelVersion
    public let calibrationID: String
    public let matcherID: String
    public let embeddings: [[Float]]
    public let createdAt: Date
    /// Usable frames observed during enrollment (≥ stored embeddings).
    public let observationCount: Int

    public var dimension: Int { embeddings.first?.count ?? 0 }
    public var recognitionModelID: String { embeddingModel.identifier }
    public var livenessModelID: String { livenessModel.identifier }

    public init(schemaVersion: Int = currentSchemaVersion, profileID: UUID = UUID(),
                embeddingModel: ModelVersion, livenessModel: ModelVersion,
                calibrationID: String, matcherID: String,
                embeddings: [[Float]], observationCount: Int? = nil, createdAt: Date = Date()) throws {
        guard schemaVersion == Self.currentSchemaVersion else { throw TemplateValidationError.schema }
        for model in [embeddingModel, livenessModel] {
            guard Self.validIdentifier(model.identifier), Self.validIdentifier(model.version),
                  Self.validDigest(model.sha256) else { throw TemplateValidationError.modelIdentifier }
        }
        guard Self.validIdentifier(calibrationID), Self.validIdentifier(matcherID) else {
            throw TemplateValidationError.modelIdentifier
        }
        guard Self.embeddingCount.contains(embeddings.count), let dimension = embeddings.first?.count,
              Self.embeddingDimensions.contains(dimension) else { throw TemplateValidationError.dimensions }
        for embedding in embeddings {
            guard embedding.count == dimension else { throw TemplateValidationError.dimensions }
            guard embedding.allSatisfy(\.isFinite) else { throw TemplateValidationError.nonFinite }
            guard Self.isUnitNorm(embedding) else { throw TemplateValidationError.notNormalized }
        }
        let observations = observationCount ?? embeddings.count
        guard (embeddings.count...Self.maximumObservations).contains(observations) else {
            throw TemplateValidationError.observations
        }
        let timestamp = createdAt.timeIntervalSince1970
        guard timestamp.isFinite, (0...4_102_444_800).contains(timestamp) else {
            throw TemplateValidationError.timestamp
        }
        self.schemaVersion = schemaVersion
        self.profileID = profileID
        self.embeddingModel = embeddingModel
        self.livenessModel = livenessModel
        self.calibrationID = calibrationID
        self.matcherID = matcherID
        self.embeddings = embeddings
        self.observationCount = observations
        self.createdAt = createdAt
    }

    /// Enrollment convenience: binds the template to the calibration in use.
    public init(calibration: ModelCalibration, embeddings: [[Float]], observationCount: Int? = nil,
                profileID: UUID = UUID(), createdAt: Date = Date()) throws {
        try self.init(profileID: profileID, embeddingModel: calibration.embeddingModel,
                      livenessModel: calibration.livenessModel, calibrationID: calibration.calibrationID,
                      matcherID: calibration.matcherID, embeddings: embeddings,
                      observationCount: observationCount, createdAt: createdAt)
    }

    /// True only for the exact model pair, calibration and matcher that enrolled it.
    public func isBound(to calibration: ModelCalibration) -> Bool {
        embeddingModel == calibration.embeddingModel && livenessModel == calibration.livenessModel
            && calibrationID == calibration.calibrationID && matcherID == calibration.matcherID
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, profileID, embeddingModel, livenessModel, calibrationID, matcherID
        case embeddings, observationCount, createdAt
    }

    /// Decoding re-runs every validation rule: stored data is untrusted.
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(schemaVersion: values.decode(Int.self, forKey: .schemaVersion),
                      profileID: values.decode(UUID.self, forKey: .profileID),
                      embeddingModel: values.decode(ModelVersion.self, forKey: .embeddingModel),
                      livenessModel: values.decode(ModelVersion.self, forKey: .livenessModel),
                      calibrationID: values.decode(String.self, forKey: .calibrationID),
                      matcherID: values.decode(String.self, forKey: .matcherID),
                      embeddings: values.decode([[Float]].self, forKey: .embeddings),
                      observationCount: values.decode(Int.self, forKey: .observationCount),
                      createdAt: values.decode(Date.self, forKey: .createdAt))
    }

    public static func decode(_ data: Data) throws -> Self {
        guard data.count <= maximumEncodedBytes else { throw TemplateValidationError.payloadTooLarge }
        return try JSONDecoder().decode(Self.self, from: data)
    }

    public func encoded() throws -> Data {
        let data = try JSONEncoder().encode(self)
        guard data.count <= Self.maximumEncodedBytes else { throw TemplateValidationError.payloadTooLarge }
        return data
    }

    // MARK: - Validation helpers

    private static let identifierCharacters =
        CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-")

    static func validIdentifier(_ value: String, limit: Int = 96) -> Bool {
        !value.isEmpty && value.utf8.count <= limit && value.unicodeScalars.allSatisfy(identifierCharacters.contains)
    }

    /// Lowercase hex SHA-256 of the installed model artifact.
    static func validDigest(_ value: String) -> Bool {
        value.utf8.count == 64 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    /// Finite, supported dimension and L2 norm within 1 %.
    static func isUnitNorm(_ vector: [Float]) -> Bool {
        guard embeddingDimensions.contains(vector.count), vector.allSatisfy(\.isFinite) else { return false }
        let norm = sqrt(vector.reduce(0.0) { $0 + Double($1) * Double($1) })
        return abs(norm - 1) <= 0.01
    }
}

public enum TemplateValidationError: Error, Equatable {
    case schema, modelIdentifier, dimensions, nonFinite, notNormalized, observations, timestamp, payloadTooLarge
}
