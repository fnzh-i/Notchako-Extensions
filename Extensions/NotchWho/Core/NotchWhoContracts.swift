import CoreGraphics
import CoreVideo
import Foundation
import NotchWhoContract

// Types shared by every part of the engine. `NotchWhoPhase` and `LookDirection`
// are not here: Notchako needs them too, so they live in `NotchWhoContract`.
// How a phase looks in the notch is Notchako's business, not the engine's.

// MARK: - Camera and vision

public enum CameraEvent: Equatable, Sendable {
    case started
    case unavailable(String)
    case interrupted
}

/// One short-lived, event-driven camera session (built-in camera, 640×480, ≤15 fps,
/// at most one pending frame, no audio, no recording). All callbacks arrive on the
/// source's private serial queue.
protocol FrameSource: AnyObject, Sendable {
    func start(onFrame: @escaping @Sendable (CVPixelBuffer, TimeInterval) -> Void,
               onEvent: @escaping @Sendable (CameraEvent) -> Void)
    /// Completion runs after the session has stopped and inputs/outputs are removed.
    func stop(completion: @escaping @Sendable () -> Void)
}

public enum QualityVerdict: String, Equatable, Sendable {
    case usable, noFace, multipleFaces, tooDark, blurred, tooSmall, offAngle, occluded
}

/// Per-frame measurements. Contains no image data.
public struct FaceSample: Equatable, Sendable {
    public let timestamp: TimeInterval
    public let faceCount: Int
    /// Vision normalized coordinates (origin bottom-left).
    public let boundingBox: CGRect
    /// Radians, nil when Vision did not report them.
    public let yaw: Float?
    public let pitch: Float?
    public let roll: Float?
    public let captureQuality: Float?
    public let luminance: Double
    public let sharpness: Double

    public init(timestamp: TimeInterval, faceCount: Int, boundingBox: CGRect, yaw: Float?, pitch: Float?, roll: Float?,
                captureQuality: Float?, luminance: Double, sharpness: Double) {
        self.timestamp = timestamp; self.faceCount = faceCount; self.boundingBox = boundingBox
        self.yaw = yaw; self.pitch = pitch; self.roll = roll
        self.captureQuality = captureQuality; self.luminance = luminance; self.sharpness = sharpness
    }
}

/// Result of analysing one frame. Pixel buffers are transient and must never be stored.
struct FaceAnalysis: @unchecked Sendable {
    let sample: FaceSample
    let verdict: QualityVerdict
    /// Similarity-aligned face crop sized for the embedding model (nil unless usable).
    let alignedFace: CVPixelBuffer?
    /// Wider context crop sized for the liveness model (nil unless usable).
    let livenessCrop: CVPixelBuffer?
}

protocol FaceAnalyzing: AnyObject {
    /// Called on the capture queue. Crops are produced only for usable frames and
    /// only for the models that are installed (nil configuration = skip that crop).
    func analyze(_ buffer: CVPixelBuffer, at timestamp: TimeInterval,
                 embedding: PreprocessingConfiguration?, liveness: PreprocessingConfiguration?) throws -> FaceAnalysis
}

// MARK: - Models (model-agnostic: recognition and liveness are replaceable independently)

/// Exact identity of one model artifact. Templates and calibrations bind to this.
public struct ModelVersion: Codable, Equatable, Hashable, Sendable {
    public let identifier: String      // e.g. "sface-2021dec-fp16"
    public let version: String
    public let sha256: String          // of the installed artifact
    public init(identifier: String, version: String, sha256: String) {
        self.identifier = identifier; self.version = version; self.sha256 = sha256
    }
}

public enum ModelAvailability: Equatable, Sendable {
    case notInstalled
    case invalid(String)               // manifest/checksum/shape problems
    case licenseUnconfirmed            // manifest lacks an explicit redistribution grant
    case unvalidated                   // no measured calibration for this exact model pair
    case ready
}

/// How a face crop is produced and normalised before inference.
public struct PreprocessingConfiguration: Codable, Equatable, Sendable {
    public enum Alignment: String, Codable, Sendable {
        case fivePointSimilarity       // ArcFace-style 5 landmark warp (SFace, MobileFaceNet…)
        case scaledBoundingBox         // square crop around the face box × `cropScale` (MiniFASNet…)
    }
    public enum ChannelOrder: String, Codable, Sendable { case rgb, bgr }
    public let width: Int
    public let height: Int
    public let alignment: Alignment
    public let cropScale: Double
    public let channelOrder: ChannelOrder
    /// value = (pixel - mean) * scale, per channel in `channelOrder`.
    public let mean: [Float]
    public let scale: [Float]
    public init(width: Int, height: Int, alignment: Alignment, cropScale: Double = 1,
                channelOrder: ChannelOrder, mean: [Float], scale: [Float]) {
        self.width = width; self.height = height; self.alignment = alignment; self.cropScale = cropScale
        self.channelOrder = channelOrder; self.mean = mean; self.scale = scale
    }
}

/// Everything needed to run one model; parsed from an installed manifest.
public struct ModelConfiguration: Codable, Equatable, Sendable {
    public enum Role: String, Codable, Sendable { case embedding, liveness }
    public let role: Role
    public let version: ModelVersion
    public let file: String            // .mlmodelc / .mlpackage / .mlmodel, relative to the manifest
    public let inputName: String
    public let outputName: String
    public let preprocessing: PreprocessingConfiguration
    public let embeddingDimension: Int?   // embedding role
    public let liveClassIndex: Int?       // liveness role (softmax index meaning "live")
    public let license: String            // SPDX id or license name
    public let redistributionConfirmed: Bool
    public init(role: Role, version: ModelVersion, file: String, inputName: String, outputName: String,
                preprocessing: PreprocessingConfiguration, embeddingDimension: Int?, liveClassIndex: Int?,
                license: String, redistributionConfirmed: Bool) {
        self.role = role; self.version = version; self.file = file; self.inputName = inputName
        self.outputName = outputName; self.preprocessing = preprocessing; self.embeddingDimension = embeddingDimension
        self.liveClassIndex = liveClassIndex; self.license = license; self.redistributionConfirmed = redistributionConfirmed
    }
}

/// Thresholds measured for one exact embedding model + liveness model + matcher. Never guessed.
public struct ModelCalibration: Codable, Equatable, Sendable {
    public let calibrationID: String
    public let embeddingModel: ModelVersion
    public let livenessModel: ModelVersion
    public let matcherID: String
    public let matchThreshold: Float
    public let livenessThreshold: Float
    public init(calibrationID: String, embeddingModel: ModelVersion, livenessModel: ModelVersion, matcherID: String,
                matchThreshold: Float, livenessThreshold: Float) {
        self.calibrationID = calibrationID; self.embeddingModel = embeddingModel; self.livenessModel = livenessModel
        self.matcherID = matcherID; self.matchThreshold = matchThreshold; self.livenessThreshold = livenessThreshold
    }
}

/// Compares two L2-normalised embeddings. Higher = more similar, range [-1, 1].
public protocol FaceMatchingProvider: Sendable {
    var identifier: String { get }
    func similarity(_ a: [Float], _ b: [Float]) -> Float
}

public typealias LivenessDetectionProvider = LivenessProvider

/// Supplies the models. With no licensed, validated models installed, `availability`
/// is not `.ready` and every identity path fails closed.
protocol ModelCatalog: Sendable {
    var embeddingAvailability: ModelAvailability { get }
    var livenessAvailability: ModelAvailability { get }
    var embeddingConfiguration: ModelConfiguration? { get }
    var livenessConfiguration: ModelConfiguration? { get }
    var calibration: ModelCalibration? { get }
    var matcher: any FaceMatchingProvider { get }
    /// Human-readable reason shown in Settings when not ready.
    var statusMessage: String { get }
    func embeddingProvider() throws -> any FaceEmbeddingProvider
    func livenessProvider() throws -> any LivenessProvider
}

extension ModelCatalog {
    /// Ready only when both models and a matching calibration are present.
    var isReady: Bool {
        guard embeddingAvailability == .ready, livenessAvailability == .ready,
              let calibration, let embeddingConfiguration, let livenessConfiguration else { return false }
        return calibration.embeddingModel == embeddingConfiguration.version
            && calibration.livenessModel == livenessConfiguration.version
            && calibration.matcherID == matcher.identifier
    }
}

// MARK: - Liveness challenges

public enum ChallengeOutcome: Equatable, Sendable { case pending, passed, failed }

// MARK: - Storage

/// Encrypted on-device facial template storage (CryptoKit AES-GCM, key in Keychain).
/// Saving, replacing and deleting require native authentication; reading for a
/// verification session does not prompt.
protocol BiometricVaulting: AnyObject {
    var hasProfile: Bool { get }
    func load() throws -> BiometricTemplate?
    func save(_ template: BiometricTemplate, reason: String) async throws
    func delete(reason: String) async throws
}

// MARK: - Enrollment and settings surface

public enum EnrollmentStep: Equatable, Sendable {
    case notStarted, authenticating, requestingCamera
    case capturing(LookDirection?)   // nil = look straight at the camera
    case processing, verifying, completed
    case failed(String)
    case cancelled
}

public struct EnrollmentProgress: Equatable, Sendable {
    public let accepted: Int
    public let target: Int
    public init(accepted: Int, target: Int) { self.accepted = accepted; self.target = target }
    public var fraction: Double { target > 0 ? min(1, Double(accepted) / Double(target)) : 0 }
}

public enum RecognitionPerformanceMode: String, CaseIterable, Sendable, Identifiable {
    case balanced, efficient
    public var id: Self { self }
    /// Frames per second handed to inference.
    public var inferenceFPS: Double { self == .balanced ? 10 : 5 }
}
