import CoreML
import CoreVideo
import Foundation

/// Face embedding from an installed Core ML model. Output is checked against the
/// configured dimension and L2-normalised. `isValidated` is true only when the
/// provider came from a catalog whose models and calibration are all ready.
final class CoreMLEmbeddingProvider: FaceEmbeddingProvider, @unchecked Sendable {
    let configuration: ModelConfiguration
    let isValidated: Bool
    var modelID: String { configuration.version.identifier }
    private let runner: CoreMLModelRunner
    private let dimension: Int

    /// Never validated on its own: only `InstalledModelCatalog` may vouch for a model.
    convenience init(configuration: ModelConfiguration, directory: URL) throws {
        try self.init(configuration: configuration, directory: directory, validated: false)
    }

    init(configuration: ModelConfiguration, directory: URL, validated: Bool) throws {
        guard ModelValidation.problem(in: configuration, expectedRole: .embedding) == nil,
              let dimension = configuration.embeddingDimension else { throw ModelRuntimeError.wrongRole }
        self.configuration = configuration
        self.dimension = dimension
        self.isValidated = validated
        runner = try CoreMLModelRunner(configuration: configuration, directory: directory, outputCount: dimension)
    }

    func embedding(for alignedFace: CVPixelBuffer) throws -> [Float] {
        let raw = try runner.predict(alignedFace)
        guard raw.count == dimension else { throw ModelRuntimeError.dimensionMismatch(expected: dimension, actual: raw.count) }
        return try VectorMath.l2Normalized(raw)
    }
}

// MARK: - Shared Core ML runner

/// Loads one model lazily on first use, keeps a single reusable input tensor, and
/// releases the model (and any temporary compiled copy) on deinit. Calls are
/// serialised by a lock; callers run it on their inference queue, never the main thread.
final class CoreMLModelRunner: @unchecked Sendable {
    private enum Input {
        case tensor(MLMultiArray, TensorPreprocessor.Layout, MLFeatureProvider)
        case image
    }

    private let configuration: ModelConfiguration
    private let artifactURL: URL
    private let preprocessor: TensorPreprocessor
    private let outputCount: Int?
    private let lock = NSLock()
    private var model: MLModel?
    private var input: Input?
    private var compiledCopy: URL?

    init(configuration: ModelConfiguration, directory: URL, outputCount: Int?) throws {
        guard ModelValidation.relativeFileIsSafe(configuration.file) else { throw ModelRuntimeError.inputMissing(configuration.file) }
        self.configuration = configuration
        artifactURL = directory.appendingPathComponent(configuration.file)
        preprocessor = try TensorPreprocessor(configuration.preprocessing)
        self.outputCount = outputCount
    }

    deinit {
        if let compiledCopy { try? FileManager.default.removeItem(at: compiledCopy) }
    }

    func predict(_ buffer: CVPixelBuffer) throws -> [Float] {
        lock.lock(); defer { lock.unlock() }
        let (model, input) = try loaded()
        let features: MLFeatureProvider
        switch input {
        case .tensor(let array, let layout, let provider):
            try preprocessor.fill(array, from: buffer, layout: layout)
            features = provider   // wraps the same array, refilled in place
        case .image:
            let (w, h) = (CVPixelBufferGetWidth(buffer), CVPixelBufferGetHeight(buffer))
            guard w == configuration.preprocessing.width, h == configuration.preprocessing.height else {
                throw ModelRuntimeError.pixelBufferSize(expected: "\(configuration.preprocessing.width)×\(configuration.preprocessing.height)",
                                                        actual: "\(w)×\(h)")
            }
            features = try MLDictionaryFeatureProvider(dictionary: [configuration.inputName: MLFeatureValue(pixelBuffer: buffer)])
        }
        let result = try model.prediction(from: features)
        guard let output = result.featureValue(for: configuration.outputName)?.multiArrayValue else {
            throw ModelRuntimeError.outputMissing(configuration.outputName)
        }
        return try TensorPreprocessor.floats(from: output)
    }

    private func loaded() throws -> (MLModel, Input) {
        if let model, let input { return (model, input) }
        // Re-check the artifact right before loading so a file swapped after the
        // catalog was evaluated is never run.
        guard try ModelChecksum.sha256(of: artifactURL) == configuration.version.sha256 else {
            throw ModelRuntimeError.checksumMismatch
        }
        var url = artifactURL
        if artifactURL.pathExtension.lowercased() != "mlmodelc" {
            // .mlmodel / .mlpackage must be compiled; Core ML writes the result to a
            // temporary directory, which we delete on deinit.
            url = try MLModel.compileModel(at: artifactURL)
            compiledCopy = url
        }
        let options = MLModelConfiguration()
        // .all lets Core ML place layers on the Neural Engine (fastest, lowest power),
        // the GPU, or the CPU. ANE first-load compiles take a moment but run cool;
        // CPU-only would be predictable but several times slower and warmer.
        options.computeUnits = .all
        let model = try MLModel(contentsOf: url, configuration: options)
        let input = try bindInput(of: model)
        try checkOutput(of: model)
        self.model = model
        self.input = input
        return (model, input)
    }

    private func bindInput(of model: MLModel) throws -> Input {
        let p = configuration.preprocessing
        guard let description = model.modelDescription.inputDescriptionsByName[configuration.inputName] else {
            throw ModelRuntimeError.inputMissing(configuration.inputName)
        }
        switch description.type {
        case .multiArray:
            guard let constraint = description.multiArrayConstraint else { throw ModelRuntimeError.unsupportedInput("no tensor shape") }
            let shape = constraint.shape.map(\.intValue)
            let layout = try TensorPreprocessor.layout(for: shape, width: p.width, height: p.height)
            let type: MLMultiArrayDataType = constraint.dataType == .float16 ? .float16 : .float32
            let array = try MLMultiArray(shape: constraint.shape, dataType: type)
            let provider = try MLDictionaryFeatureProvider(dictionary: [configuration.inputName: MLFeatureValue(multiArray: array)])
            return .tensor(array, layout, provider)
        case .image:
            // Image inputs normalise inside the model, so the manifest must not ask for more.
            guard let constraint = description.imageConstraint,
                  constraint.pixelsWide == p.width, constraint.pixelsHigh == p.height,
                  p.mean.allSatisfy({ $0 == 0 }), p.scale.allSatisfy({ $0 == 1 }) else {
                throw ModelRuntimeError.unsupportedInput("image input must match the configured size with mean 0 and scale 1")
            }
            return .image
        default:
            throw ModelRuntimeError.unsupportedInput("input must be a tensor or an image")
        }
    }

    private func checkOutput(of model: MLModel) throws {
        guard let description = model.modelDescription.outputDescriptionsByName[configuration.outputName],
              description.type == .multiArray else { throw ModelRuntimeError.outputMissing(configuration.outputName) }
        // Flexible shapes report 0 or nothing; only a fully known shape is checked here.
        let shape = description.multiArrayConstraint?.shape.map(\.intValue) ?? []
        if let outputCount, !shape.isEmpty, shape.allSatisfy({ $0 > 0 }) {
            let count = shape.reduce(1, *)
            guard count == outputCount else { throw ModelRuntimeError.dimensionMismatch(expected: outputCount, actual: count) }
        }
    }
}
