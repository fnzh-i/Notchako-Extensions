import CoreML
import CoreVideo
import CryptoKit
import Foundation
import Testing
@testable import NotchWhoEngine

/// No real model is used: artifacts are placeholder bytes whose checksums the
/// manifests declare, so every path up to Core ML loading is exercised.
@Suite struct ModelCatalogTests {
    /// One folder per test under the system temporary directory, removed when the test ends.
    private final class Workspace {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("notchwho-models-\(UUID().uuidString)", isDirectory: true)
        deinit { try? FileManager.default.removeItem(at: root) }
    }

    private let workspace = Workspace()

    private func makeDirectory() throws -> URL {
        let url = workspace.root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private static func hex(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }

    private static let embeddingBytes = Data("placeholder embedding model".utf8)
    private static let livenessBytes = Data("placeholder liveness model".utf8)

    private func preprocessing(width: Int = 112, mean: [Float] = [127.5], scale: [Float] = [1 / 128]) -> PreprocessingConfiguration {
        PreprocessingConfiguration(width: width, height: 112, alignment: .fivePointSimilarity, channelOrder: .rgb, mean: mean, scale: scale)
    }

    private func embedding(sha: String? = nil, file: String = "embedding.mlmodel", redistributable: Bool = true,
                           role: ModelConfiguration.Role = .embedding,
                           preprocessing: PreprocessingConfiguration? = nil) -> ModelConfiguration {
        ModelConfiguration(role: role, version: ModelVersion(identifier: "test-embed", version: "1", sha256: sha ?? Self.hex(Self.embeddingBytes)),
                           file: file, inputName: "input", outputName: "embedding", preprocessing: preprocessing ?? self.preprocessing(),
                           embeddingDimension: 128, liveClassIndex: nil, license: "MIT", redistributionConfirmed: redistributable)
    }

    private func liveness() -> ModelConfiguration {
        ModelConfiguration(role: .liveness, version: ModelVersion(identifier: "test-live", version: "1", sha256: Self.hex(Self.livenessBytes)),
                           file: "liveness.mlmodel", inputName: "input", outputName: "logits",
                           preprocessing: PreprocessingConfiguration(width: 80, height: 80, alignment: .scaledBoundingBox, cropScale: 2.7,
                                                                     channelOrder: .bgr, mean: [0], scale: [1]),
                           embeddingDimension: nil, liveClassIndex: 1, license: "Apache-2.0", redistributionConfirmed: true)
    }

    private func calibration(embedding: ModelVersion? = nil, matcher: String = "cosine-v1", match: Float = 0.6, live: Float = 0.9) -> ModelCalibration {
        ModelCalibration(calibrationID: "cal-1", embeddingModel: embedding ?? self.embedding().version,
                         livenessModel: liveness().version, matcherID: matcher, matchThreshold: match, livenessThreshold: live)
    }

    /// Writes artifacts plus a manifest and returns a fresh catalog for that folder.
    private func install(_ manifest: ModelManifest? = nil, artifacts: Bool = true) throws -> InstalledModelCatalog {
        let directory = try makeDirectory()
        if artifacts {
            try Self.embeddingBytes.write(to: directory.appendingPathComponent("embedding.mlmodel"))
            try Self.livenessBytes.write(to: directory.appendingPathComponent("liveness.mlmodel"))
        }
        let manifest = manifest ?? ModelManifest(formatVersion: 1, embedding: embedding(), liveness: liveness(), calibration: calibration())
        try JSONEncoder().encode(manifest).write(to: directory.appendingPathComponent("manifest.json"))
        return InstalledModelCatalog(directory: directory)
    }

    private func manifest(embedding: ModelConfiguration? = nil, liveness: ModelConfiguration?? = nil,
                          calibration: ModelCalibration?? = nil) -> ModelManifest {
        ModelManifest(formatVersion: 1, embedding: embedding ?? self.embedding(),
                      liveness: liveness ?? self.liveness(), calibration: calibration ?? self.calibration())
    }

    // MARK: Catalog

    @Test func emptyFolderIsNotInstalledAndFailsClosed() throws {
        let catalog = InstalledModelCatalog(directory: try makeDirectory())
        #expect(catalog.embeddingAvailability == .notInstalled)
        #expect(catalog.livenessAvailability == .notInstalled)
        #expect(!catalog.isReady)
        #expect(catalog.statusMessage.contains("No face models are installed"))
        #expect(throws: ModelAvailabilityError.self) { try catalog.embeddingProvider() }
        #expect(throws: ModelAvailabilityError.self) { try catalog.livenessProvider() }

        let fallback = UnavailableModelCatalog()
        #expect(fallback.embeddingAvailability == .notInstalled && !fallback.isReady)
        #expect(throws: ModelAvailabilityError.self) { try fallback.embeddingProvider() }
    }

    @Test func defaultDirectoryIsUnderApplicationSupport() {
        #expect(InstalledModelCatalog.defaultDirectory.path.hasSuffix("Library/Application Support/NotchWho/Models"))
    }

    @Test func licensedCheckedCalibratedPairIsReady() throws {
        let catalog = try install()
        #expect(catalog.embeddingAvailability == .ready)
        #expect(catalog.livenessAvailability == .ready)
        #expect(catalog.isReady)
        #expect(catalog.statusMessage.hasPrefix("Models ready"))
        let embedder = try catalog.embeddingProvider()
        let liveness = try catalog.livenessProvider()
        #expect(embedder.isValidated && liveness.isValidated)
        #expect(embedder.modelID == "test-embed")
        // Built outside the catalog, a provider never vouches for itself.
        #expect(try !CoreMLEmbeddingProvider(configuration: embedding(), directory: catalog.directory).isValidated)
    }

    @Test func validationMatrix() throws {
        let missing = try install(artifacts: false)
        #expect(missing.embeddingAvailability == .invalid("missing file"))
        #expect(missing.statusMessage.contains("embedding.mlmodel is missing"))

        let badChecksum = try install(manifest(embedding: embedding(sha: String(repeating: "0", count: 64))))
        #expect(badChecksum.embeddingAvailability == .invalid("checksum mismatch"))
        #expect(badChecksum.livenessAvailability == .ready)
        #expect(!badChecksum.isReady)

        let unlicensed = try install(manifest(embedding: embedding(redistributable: false)))
        #expect(unlicensed.embeddingAvailability == .licenseUnconfirmed)

        let otherVersion = ModelVersion(identifier: "test-embed", version: "2", sha256: Self.hex(Self.embeddingBytes))
        let staleCalibration = try install(manifest(calibration: calibration(embedding: otherVersion)))
        #expect(staleCalibration.embeddingAvailability == .unvalidated)
        #expect(staleCalibration.livenessAvailability == .ready)
        #expect(!staleCalibration.isReady)

        let otherMatcher = try install(manifest(calibration: calibration(matcher: "euclidean-v1")))
        #expect(otherMatcher.embeddingAvailability == .unvalidated && otherMatcher.livenessAvailability == .unvalidated)

        let uncalibrated = try install(manifest(calibration: .some(nil)))
        #expect(uncalibrated.embeddingAvailability == .unvalidated && !uncalibrated.isReady)

        // JSON cannot carry NaN, so the validator is checked directly for it.
        #expect(ModelValidation.problem(in: calibration(match: .nan)) != nil)
        for threshold: Float in [0, 1, 1.5, -0.2] {
            let catalog = try install(manifest(calibration: calibration(match: threshold)))
            #expect(catalog.embeddingAvailability != .ready, "threshold \(threshold)")
            #expect(catalog.calibration == nil)
        }

        for bad in [preprocessing(width: 0), preprocessing(width: 1024), preprocessing(mean: [1, 2]),
                    preprocessing(scale: [0]), preprocessing(scale: [1, 1, 1, 1])] {
            let catalog = try install(manifest(embedding: embedding(preprocessing: bad)))
            guard case .invalid = catalog.embeddingAvailability else { Issue.record("accepted \(bad)"); continue }
            #expect(catalog.embeddingConfiguration == nil)
        }

        for file in ["../embedding.mlmodel", "/tmp/embedding.mlmodel", "embedding.onnx", "a//b.mlmodel", ""] {
            guard case .invalid = try install(manifest(embedding: embedding(file: file))).embeddingAvailability else {
                Issue.record("accepted path \(file)"); continue
            }
        }

        #expect(ModelValidation.problem(in: preprocessing(scale: [.infinity, 1, 1])) != nil)

        let swapped = try install(manifest(embedding: embedding(role: .liveness)))
        guard case .invalid = swapped.embeddingAvailability else { Issue.record("role swap accepted"); return }

        let noLiveness = try install(manifest(liveness: .some(nil)))
        #expect(noLiveness.livenessAvailability == .notInstalled)
        #expect(noLiveness.embeddingAvailability == .ready)
        #expect(!noLiveness.isReady)
        #expect(throws: ModelAvailabilityError.self) { try noLiveness.livenessProvider() }
    }

    @Test func manifestFormatVersionAndSyntaxAreChecked() throws {
        let future = try install(ModelManifest(formatVersion: 2, embedding: embedding(), liveness: liveness(), calibration: calibration()))
        #expect(future.embeddingAvailability == .invalid("unsupported manifest version 2"))
        #expect(future.livenessAvailability == future.embeddingAvailability)
        #expect(future.statusMessage.contains("format version 2"))

        #expect(throws: ModelManifest.DecodeError.self) { try ModelManifest.decode(Data("{".utf8)) }
        #expect(throws: ModelManifest.DecodeError.unsupportedFormatVersion(0)) { try ModelManifest.decode(Data(#"{"formatVersion":0}"#.utf8)) }
        #expect(throws: ModelManifest.DecodeError.tooLarge) { try ModelManifest.decode(Data(count: 70_000)) }
        // Both slots and the calibration are optional.
        #expect(try ModelManifest.decode(Data(#"{"formatVersion":1}"#.utf8)).embedding == nil)
    }

    @Test func artifactChangedAfterEvaluationIsNeverLoaded() throws {
        let catalog = try install()
        let provider = try catalog.embeddingProvider()
        try Data("swapped".utf8).write(to: catalog.directory.appendingPathComponent("embedding.mlmodel"))
        let face = try Self.pixelBuffer(width: 112, height: 112, pixels: Array(repeating: [0, 0, 0, 255], count: 112 * 112))
        #expect(throws: ModelRuntimeError.checksumMismatch) { try provider.embedding(for: face) }
    }

    @Test func placeholderArtifactFailsToLoadInsteadOfProducingEvidence() throws {
        let catalog = try install()
        let face = try Self.pixelBuffer(width: 80, height: 80, pixels: Array(repeating: [0, 0, 0, 255], count: 80 * 80))
        #expect(throws: (any Error).self) { try catalog.livenessProvider().score(for: face, timestamp: 1) }
    }

    // MARK: Checksums

    @Test func checksumOfFilesAndDirectories() throws {
        let directory = try makeDirectory()
        let file = directory.appendingPathComponent("abc.bin")
        try Data("abc".utf8).write(to: file)
        #expect(try ModelChecksum.sha256(of: file) == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")

        let bundle = directory.appendingPathComponent("model.mlmodelc", isDirectory: true)
        try FileManager.default.createDirectory(at: bundle.appendingPathComponent("weights"), withIntermediateDirectories: true)
        try Data("w".utf8).write(to: bundle.appendingPathComponent("weights/weight.bin"))
        try Data("m".utf8).write(to: bundle.appendingPathComponent("model.mil"))
        var expected = SHA256()
        for (path, body) in [("model.mil", "m"), ("weights/weight.bin", "w")] {
            expected.update(data: Data(path.utf8) + Data([0]))
            withUnsafeBytes(of: UInt64(body.utf8.count).bigEndian) { expected.update(bufferPointer: $0) }
            expected.update(data: Data(body.utf8))
        }
        let digest = expected.finalize().map { String(format: "%02x", $0) }.joined()
        #expect(try ModelChecksum.sha256(of: bundle) == digest)

        // Finder metadata does not change the checksum; links are refused.
        try Data("x".utf8).write(to: bundle.appendingPathComponent(".DS_Store"))
        #expect(try ModelChecksum.sha256(of: bundle) == digest)
        try FileManager.default.createSymbolicLink(at: bundle.appendingPathComponent("link"), withDestinationURL: file)
        #expect(throws: ModelChecksum.Failure.symbolicLink) { try ModelChecksum.sha256(of: bundle) }
        #expect(throws: ModelChecksum.Failure.missing) { try ModelChecksum.sha256(of: directory.appendingPathComponent("nope")) }
    }

    // MARK: Matching and math

    @Test func cosineMatcherMath() {
        let matcher = CosineMatcher()
        #expect(matcher.identifier == "cosine-v1")
        #expect(abs(matcher.similarity([1, 0, 0], [1, 0, 0]) - 1) < 1e-6)
        #expect(abs(matcher.similarity([1, 0], [0, 1])) < 1e-6)
        #expect(abs(matcher.similarity([1, 0], [-1, 0]) + 1) < 1e-6)
        // Unnormalised input is normalised defensively: scale does not matter.
        #expect(abs(matcher.similarity([3, 4], [6, 8]) - 1) < 1e-6)
        #expect(abs(matcher.similarity([1, 1], [1, 0]) - 0.70710677) < 1e-5)
        // Malformed input is least similar, never a match.
        #expect(matcher.similarity([1, 0], [1, 0, 0]) == -1)
        #expect(matcher.similarity([], []) == -1)
        #expect(matcher.similarity([0, 0], [1, 0]) == -1)
        #expect(matcher.similarity([.nan, 1], [1, 0]) == -1)
    }

    @Test func normalisationAndSoftmax() throws {
        let unit = try VectorMath.l2Normalized([3, 4])
        #expect(abs(unit[0] - 0.6) < 1e-6 && abs(unit[1] - 0.8) < 1e-6)
        #expect(throws: VectorMath.Failure.zeroNorm) { try VectorMath.l2Normalized([0, 0]) }
        #expect(throws: VectorMath.Failure.nonFinite) { try VectorMath.l2Normalized([.infinity]) }

        let soft = try VectorMath.softmax([1000, 1000])   // stable with large logits
        #expect(abs(soft[0] - 0.5) < 1e-6 && abs(soft[1] - 0.5) < 1e-6)
        let three = try VectorMath.softmax([0, 1, 2])
        #expect(abs(three.reduce(0, +) - 1) < 1e-5 && three[2] > three[1] && three[1] > three[0])

        // Probabilities pass through; logits are softmaxed; a single logit uses a sigmoid.
        #expect(try VectorMath.classProbability([0.2, 0.8], index: 1) == 0.8)
        #expect(abs(try VectorMath.classProbability([0, 2], index: 1) - 0.8807971) < 1e-5)
        #expect(try VectorMath.classProbability([0.3], index: 0) == 0.3)
        #expect(abs(try VectorMath.classProbability([-3], index: 0) - 0.047425874) < 1e-5)
        #expect(throws: ModelRuntimeError.classIndexOutOfRange) { try VectorMath.classProbability([0.5, 0.5], index: 2) }
        #expect(throws: VectorMath.Failure.nonFinite) { try VectorMath.classProbability([.nan, 1], index: 0) }
    }

    // MARK: Preprocessing

    /// BGRA buffer from RGBA-ordered pixels ([r, g, b, a]).
    private static func pixelBuffer(width: Int, height: Int, pixels: [[UInt8]]) throws -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        guard CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA, nil, &buffer) == kCVReturnSuccess,
              let buffer else { throw ModelRuntimeError.unsupportedInput("test buffer") }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        let base = CVPixelBufferGetBaseAddress(buffer)!.assumingMemoryBound(to: UInt8.self)
        let rowBytes = CVPixelBufferGetBytesPerRow(buffer)
        for y in 0..<height {
            for x in 0..<width {
                let p = pixels[y * width + x], target = base + y * rowBytes + x * 4
                target[0] = p[2]; target[1] = p[1]; target[2] = p[0]; target[3] = p[3]
            }
        }
        return buffer
    }

    /// 2×2: red, green / blue, white.
    private func sample() throws -> CVPixelBuffer {
        try Self.pixelBuffer(width: 2, height: 2, pixels: [[255, 0, 0, 255], [0, 255, 0, 255], [0, 0, 255, 255], [255, 255, 255, 255]])
    }

    private func tiny(_ order: PreprocessingConfiguration.ChannelOrder, mean: [Float] = [0], scale: [Float] = [1]) -> PreprocessingConfiguration {
        PreprocessingConfiguration(width: 2, height: 2, alignment: .fivePointSimilarity, channelOrder: order, mean: mean, scale: scale)
    }

    @Test func preprocessingChannelOrderAndLayout() throws {
        let rgb = try TensorPreprocessor(tiny(.rgb)).values(from: sample(), layout: .chw)
        // Planes R, G, B; each plane row-major.
        #expect(rgb == [255, 0, 0, 255,   0, 255, 0, 255,   0, 0, 255, 255])
        let bgr = try TensorPreprocessor(tiny(.bgr)).values(from: sample(), layout: .chw)
        #expect(bgr == [0, 0, 255, 255,   0, 255, 0, 255,   255, 0, 0, 255])
        let hwc = try TensorPreprocessor(tiny(.rgb)).values(from: sample(), layout: .hwc)
        #expect(hwc == [255, 0, 0,   0, 255, 0,   0, 0, 255,   255, 255, 255])
    }

    @Test func preprocessingMeanAndScale() throws {
        // Explicit Float arithmetic also compiles under the macOS 15 runner's Swift toolchain.
        let scale: Float = 1 / 127.5
        let shared = try TensorPreprocessor(tiny(.rgb, mean: [127.5], scale: [scale])).values(from: sample(), layout: .chw)
        let rounded: [Float] = shared.prefix(4).map { ($0 * 1000).rounded() / 1000 }
        let expected: [Float] = [1, -1, -1, 1]
        #expect(rounded == expected)
        // Per-channel values apply in output channel order.
        let perChannel = try TensorPreprocessor(tiny(.rgb, mean: [255, 0, 100], scale: [1, 2, 0.5])).values(from: sample(), layout: .chw)
        #expect(perChannel == [0, -255, -255, 0,   0, 510, 0, 510,   -50, -50, 77.5, 77.5])
        #expect(throws: ModelRuntimeError.self) { try TensorPreprocessor(tiny(.rgb, mean: [1, 2])) }
    }

    @Test func layoutComesFromModelShape() throws {
        #expect(try TensorPreprocessor.layout(for: [1, 3, 112, 112], width: 112, height: 112) == .chw)
        #expect(try TensorPreprocessor.layout(for: [3, 80, 64], width: 64, height: 80) == .chw)
        #expect(try TensorPreprocessor.layout(for: [1, 80, 64, 3], width: 64, height: 80) == .hwc)
        #expect(throws: ModelRuntimeError.self) { try TensorPreprocessor.layout(for: [1, 3, 112, 112], width: 128, height: 128) }
        #expect(throws: ModelRuntimeError.self) { try TensorPreprocessor.layout(for: [2, 3, 112, 112], width: 112, height: 112) }
        #expect(throws: ModelRuntimeError.self) { try TensorPreprocessor.layout(for: [112, 112], width: 112, height: 112) }
    }

    @Test func fillsReusableMultiArraysInPlace() throws {
        let preprocessor = try TensorPreprocessor(tiny(.rgb))
        let chw = try MLMultiArray(shape: [1, 3, 2, 2], dataType: .float32)
        try preprocessor.fill(chw, from: sample(), layout: .chw)
        #expect(try TensorPreprocessor.floats(from: chw) == [255, 0, 0, 255,   0, 255, 0, 255,   0, 0, 255, 255])
        let hwc = try MLMultiArray(shape: [1, 2, 2, 3], dataType: .float16)
        try preprocessor.fill(hwc, from: sample(), layout: .hwc)
        #expect(try TensorPreprocessor.floats(from: hwc) == [255, 0, 0,   0, 255, 0,   0, 0, 255,   255, 255, 255])
        #expect(throws: ModelRuntimeError.self) { try preprocessor.fill(chw, from: sample(), layout: .hwc) }

        let wrongSize = try Self.pixelBuffer(width: 3, height: 2, pixels: Array(repeating: [0, 0, 0, 0], count: 6))
        #expect(throws: ModelRuntimeError.self) { try preprocessor.values(from: wrongSize, layout: .chw) }
        var yuv: CVPixelBuffer?
        CVPixelBufferCreate(kCFAllocatorDefault, 2, 2, kCVPixelFormatType_420YpCbCr8BiPlanarFullRange, nil, &yuv)
        #expect(throws: ModelRuntimeError.unsupportedPixelFormat(kCVPixelFormatType_420YpCbCr8BiPlanarFullRange)) {
            try preprocessor.values(from: yuv!, layout: .chw)
        }
    }

    @Test func readsStridedOutputs() throws {
        // A [2, 2] view over padded storage: rows are 3 floats apart.
        let storage = UnsafeMutablePointer<Float>.allocate(capacity: 6)
        storage.initialize(from: [1, 2, -1, 3, 4, -1], count: 6)
        let array = try MLMultiArray(dataPointer: storage, shape: [2, 2], dataType: .float32, strides: [3, 1]) { $0.deallocate() }
        #expect(try TensorPreprocessor.floats(from: array) == [1, 2, 3, 4])
        storage[0] = .nan
        #expect(throws: ModelRuntimeError.nonFiniteOutput) { try TensorPreprocessor.floats(from: array) }
    }
}
