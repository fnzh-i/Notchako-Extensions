import Foundation

/// Reads `manifest.json` from the models folder and decides, separately for the
/// recognition and liveness models, whether each may be used. Evaluation (including
/// hashing the artifacts) happens once, on first access, off whatever thread asks.
/// It never creates, moves or downloads anything.
struct InstalledModelCatalog: ModelCatalog {
    /// NotchWho/Models in NotchWho's own Application Support (inside its container when sandboxed).
    static let defaultDirectory: URL = {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return support.appendingPathComponent("NotchWho/Models", isDirectory: true)
    }()

    let directory: URL
    let matcher: any FaceMatchingProvider
    private let cache: EvaluationCache

    init(directory: URL = InstalledModelCatalog.defaultDirectory) {
        self.init(directory: directory, matcher: CosineMatcher())
    }

    init(directory: URL, matcher: any FaceMatchingProvider) {
        self.directory = directory
        self.matcher = matcher
        cache = EvaluationCache()
    }

    var embeddingAvailability: ModelAvailability { evaluation.embedding.availability }
    var livenessAvailability: ModelAvailability { evaluation.liveness.availability }
    var embeddingConfiguration: ModelConfiguration? { evaluation.embedding.configuration }
    var livenessConfiguration: ModelConfiguration? { evaluation.liveness.configuration }
    var calibration: ModelCalibration? { evaluation.calibration }

    var statusMessage: String {
        let e = evaluation
        if isReady, let embedding = e.embedding.configuration, let liveness = e.liveness.configuration, let calibration = e.calibration {
            return String(localized: "Models ready: \(embedding.version.identifier) \(embedding.version.version), \(liveness.version.identifier) \(liveness.version.version), calibration \(calibration.calibrationID).")
        }
        if let problem = e.manifestProblem { return problem }
        var parts = [String(localized: "Recognition model: \(e.embedding.reason)"),
                     String(localized: "Liveness model: \(e.liveness.reason)")]
        if e.embedding.availability == .ready, e.liveness.availability == .ready {
            parts = [String(localized: "The calibration does not cover this exact pair of models.")]
        }
        return parts.joined(separator: " ") + " " + String(localized: "NotchWho stays off until this is fixed.")
    }

    func embeddingProvider() throws -> any FaceEmbeddingProvider {
        guard embeddingAvailability == .ready, let configuration = embeddingConfiguration else {
            throw ModelAvailabilityError.validatedModelUnavailable
        }
        return try CoreMLEmbeddingProvider(configuration: configuration, directory: directory, validated: isReady)
    }

    func livenessProvider() throws -> any LivenessProvider {
        guard livenessAvailability == .ready, let configuration = livenessConfiguration else {
            throw ModelAvailabilityError.validatedModelUnavailable
        }
        return try CoreMLLivenessProvider(configuration: configuration, directory: directory, validated: isReady)
    }

    // MARK: Evaluation

    struct Slot: Equatable, Sendable {
        var availability: ModelAvailability
        var configuration: ModelConfiguration?
        var reason: String
    }

    struct Evaluation: Equatable, Sendable {
        var embedding: Slot
        var liveness: Slot
        var calibration: ModelCalibration?
        /// Set when the manifest itself is missing or unreadable (both slots then share it).
        var manifestProblem: String?
    }

    var evaluation: Evaluation { cache.value { Self.evaluate(directory: directory, matcherID: matcher.identifier) } }

    static func evaluate(directory: URL, matcherID: String) -> Evaluation {
        let manifestURL = directory.appendingPathComponent(ModelManifest.fileName)
        func whole(_ availability: ModelAvailability, _ message: String) -> Evaluation {
            let slot = Slot(availability: availability, configuration: nil, reason: message)
            return Evaluation(embedding: slot, liveness: slot, calibration: nil, manifestProblem: message)
        }
        guard FileManager.default.fileExists(atPath: manifestURL.path) else {
            return whole(.notInstalled, String(localized: "No face models are installed. NotchWho needs a licensed recognition model, a liveness model and a measured calibration in \(directory.path)."))
        }
        let manifest: ModelManifest
        do {
            manifest = try ModelManifest.decode(Data(contentsOf: manifestURL))
        } catch ModelManifest.DecodeError.unsupportedFormatVersion(let version) {
            return whole(.invalid("unsupported manifest version \(version)"),
                         String(localized: "The model manifest uses format version \(version), which this version of NotchWho does not understand."))
        } catch {
            return whole(.invalid("unreadable manifest"), String(localized: "The model manifest could not be read. Check that manifest.json is valid."))
        }

        // A calibration with impossible values is not used for anything.
        var calibration = manifest.calibration
        var calibrationProblem: String?
        if let value = calibration, let problem = ModelValidation.problem(in: value) {
            calibrationProblem = problem
            calibration = nil
        }
        func slot(_ configuration: ModelConfiguration?, role: ModelConfiguration.Role) -> Slot {
            guard let configuration else {
                return Slot(availability: .notInstalled, configuration: nil, reason: String(localized: "not installed."))
            }
            if let problem = ModelValidation.problem(in: configuration, expectedRole: role) {
                return Slot(availability: .invalid(problem), configuration: nil, reason: String(localized: "manifest problem: \(problem)."))
            }
            func result(_ availability: ModelAvailability, _ reason: String) -> Slot {
                Slot(availability: availability, configuration: configuration, reason: reason)
            }
            guard configuration.redistributionConfirmed else {
                return result(.licenseUnconfirmed, String(localized: "the manifest does not confirm the license (\(configuration.license)) allows use in NotchWho."))
            }
            let artifact = directory.appendingPathComponent(configuration.file)
            guard FileManager.default.fileExists(atPath: artifact.path) else {
                return result(.invalid("missing file"), String(localized: "\(configuration.file) is missing."))
            }
            guard let digest = try? ModelChecksum.sha256(of: artifact) else {
                return result(.invalid("unreadable file"), String(localized: "\(configuration.file) could not be read (symbolic links are not allowed)."))
            }
            guard digest == configuration.version.sha256 else {
                return result(.invalid("checksum mismatch"), String(localized: "\(configuration.file) does not match its SHA-256 checksum."))
            }
            if let calibrationProblem {
                return result(.invalid(calibrationProblem), String(localized: "calibration problem: \(calibrationProblem)."))
            }
            guard let calibration else {
                return result(.unvalidated, String(localized: "no measured calibration is installed."))
            }
            let bound = role == .embedding ? calibration.embeddingModel : calibration.livenessModel
            guard bound == configuration.version else {
                return result(.unvalidated, String(localized: "the calibration was measured for a different model version."))
            }
            guard calibration.matcherID == matcherID else {
                return result(.unvalidated, String(localized: "the calibration was measured for a different matcher (\(calibration.matcherID))."))
            }
            return result(.ready, String(localized: "ready."))
        }
        return Evaluation(embedding: slot(manifest.embedding, role: .embedding),
                          liveness: slot(manifest.liveness, role: .liveness),
                          calibration: calibration, manifestProblem: nil)
    }
}

/// Computes the evaluation once and shares it across copies of the catalog.
private final class EvaluationCache: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: InstalledModelCatalog.Evaluation?
    func value(_ make: () -> InstalledModelCatalog.Evaluation) -> InstalledModelCatalog.Evaluation {
        lock.lock(); defer { lock.unlock() }
        if let stored { return stored }
        let made = make()
        stored = made
        return made
    }
}

/// Production fallback: nothing installed, every identity path fails closed.
struct UnavailableModelCatalog: ModelCatalog {
    var embeddingAvailability: ModelAvailability { .notInstalled }
    var livenessAvailability: ModelAvailability { .notInstalled }
    var embeddingConfiguration: ModelConfiguration? { nil }
    var livenessConfiguration: ModelConfiguration? { nil }
    var calibration: ModelCalibration? { nil }
    var matcher: any FaceMatchingProvider { CosineMatcher() }
    var statusMessage: String {
        String(localized: "No face models are installed. NotchWho needs licensed, validated recognition and liveness models before it can recognize anyone.")
    }
    func embeddingProvider() throws -> any FaceEmbeddingProvider { throw ModelAvailabilityError.validatedModelUnavailable }
    func livenessProvider() throws -> any LivenessProvider { throw ModelAvailabilityError.validatedModelUnavailable }
}
