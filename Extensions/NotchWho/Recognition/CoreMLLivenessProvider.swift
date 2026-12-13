import CoreML
import CoreVideo
import Foundation

/// Presentation-attack score from an installed Core ML classifier: the probability,
/// in [0,1], of the class at `liveClassIndex`. Logit outputs are softmaxed (or put
/// through a sigmoid for a single output); see `VectorMath.classProbability`.
final class CoreMLLivenessProvider: LivenessProvider, @unchecked Sendable {
    let configuration: ModelConfiguration
    let isValidated: Bool
    var modelID: String { configuration.version.identifier }
    private let runner: CoreMLModelRunner
    private let liveIndex: Int

    /// Never validated on its own: only `InstalledModelCatalog` may vouch for a model.
    convenience init(configuration: ModelConfiguration, directory: URL) throws {
        try self.init(configuration: configuration, directory: directory, validated: false)
    }

    init(configuration: ModelConfiguration, directory: URL, validated: Bool) throws {
        guard ModelValidation.problem(in: configuration, expectedRole: .liveness) == nil,
              let liveIndex = configuration.liveClassIndex else { throw ModelRuntimeError.wrongRole }
        self.configuration = configuration
        self.liveIndex = liveIndex
        self.isValidated = validated
        runner = try CoreMLModelRunner(configuration: configuration, directory: directory, outputCount: nil)
    }

    func score(for face: CVPixelBuffer, timestamp: TimeInterval) throws -> Float {
        guard timestamp.isFinite else { throw ModelRuntimeError.nonFiniteOutput }
        return try VectorMath.classProbability(runner.predict(face), index: liveIndex)
    }
}
