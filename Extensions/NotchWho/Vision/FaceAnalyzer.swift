import CoreGraphics
import CoreVideo
import Foundation
import Vision

/// Detection → quality → (only for usable frames) model crops. Runs on the caller's
/// queue (the camera queue, after FrameProcessor admission); not thread-safe.
final class FaceAnalyzer: FaceAnalyzing {
    /// Swap to `.challenge` while a liveness challenge asks for a turned head.
    var limits: FaceQualityEvaluator.Limits {
        get { evaluator.limits }
        set { evaluator.limits = newValue }
    }

    private let detector = FaceDetector()
    private let alignment = FaceAlignment()
    private var evaluator = FaceQualityEvaluator()

    init() {}

    func analyze(_ buffer: CVPixelBuffer, at timestamp: TimeInterval,
                 embedding: PreprocessingConfiguration?, liveness: PreprocessingConfiguration?) throws -> FaceAnalysis {
        try autoreleasepool {
            let detection = try detector.detect(in: buffer)
            guard let face = detection.face else {
                // No single face: report whole-frame luma so darkness can be explained.
                let sample = FaceSample(timestamp: timestamp, faceCount: detection.faces.count, boundingBox: .zero,
                                        yaw: nil, pitch: nil, roll: nil, captureQuality: nil,
                                        luminance: LumaStatistics.luminance(buffer, in: CGRect(x: 0, y: 0, width: 1, height: 1)),
                                        sharpness: 0)
                return FaceAnalysis(sample: sample, verdict: evaluator.verdict(for: sample, landmarks: nil), alignedFace: nil, livenessCrop: nil)
            }
            let box = face.boundingBox
            var sample = makeSample(face, timestamp, captureQuality: nil,
                                    luminance: LumaStatistics.luminance(buffer, in: box),
                                    sharpness: LumaStatistics.sharpness(buffer, in: box))
            // Skip the landmark/quality requests when cheap checks already fail.
            if let early = evaluator.preliminaryVerdict(for: sample) {
                return FaceAnalysis(sample: sample, verdict: early, alignedFace: nil, livenessCrop: nil)
            }
            let details = try detector.details(for: face, in: buffer)
            sample = makeSample(face, timestamp, captureQuality: details.captureQuality,
                                luminance: sample.luminance, sharpness: sample.sharpness)
            var verdict = evaluator.verdict(for: sample, landmarks: FaceDetector.evidence(from: details.landmarks))
            var aligned: CVPixelBuffer?, context: CVPixelBuffer?
            if verdict == .usable {
                let marked = details.landmarks ?? face
                if let embedding {
                    aligned = alignment.crop(buffer, face: marked, configuration: embedding)
                    // Usable but unalignable means landmarks were unreliable.
                    if aligned == nil { verdict = .occluded }
                }
                if verdict == .usable, let liveness {
                    context = alignment.crop(buffer, face: marked, configuration: liveness)
                }
            }
            return FaceAnalysis(sample: sample, verdict: verdict,
                                alignedFace: verdict == .usable ? aligned : nil, livenessCrop: verdict == .usable ? context : nil)
        }
    }

    private func makeSample(_ face: VNFaceObservation, _ timestamp: TimeInterval, captureQuality: Float?,
                            luminance: Double, sharpness: Double) -> FaceSample {
        FaceSample(timestamp: timestamp, faceCount: 1, boundingBox: face.boundingBox,
                   yaw: face.yaw?.floatValue, pitch: face.pitch?.floatValue, roll: face.roll?.floatValue,
                   captureQuality: captureQuality, luminance: luminance, sharpness: sharpness)
    }
}
