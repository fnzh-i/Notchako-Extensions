import CoreGraphics
import CoreVideo
import Foundation

/// Landmark facts the occlusion heuristic needs, extracted so the verdict stays a pure function.
struct LandmarkEvidence: Equatable, Sendable {
    var confidence: Float
    var hasEyes: Bool
    var hasNose: Bool
    var hasMouth: Bool
}

/// Turns per-frame measurements into a `QualityVerdict`. Pure; thresholds are named
/// constants. Quality is a capture-condition signal only, never identity or liveness.
struct FaceQualityEvaluator: Equatable, Sendable {
    struct Limits: Equatable, Sendable {
        /// Normalised face box size (fraction of frame width/height).
        var minFaceWidth: CGFloat = 0.15
        var minFaceHeight: CGFloat = 0.2
        /// Mean ROI luma (0–255) below which the face is too dark to analyse.
        var minLuminance: Double = 40
        /// Variance of the Laplacian on the sampled luma ROI. Heuristic motion/focus-blur
        /// floor; confirm on hardware before relying on it for anything but retries.
        var minSharpness: Double = 12
        /// Apple's relative capture-quality score (0–1). Nil scores are not penalised.
        var minCaptureQuality: Float = 0.3
        /// Head pose limits in radians. Frontal capture is strict; challenges allow turns.
        var maxYaw: Float = 25 * .pi / 180
        var maxPitch: Float = 25 * .pi / 180
        var maxRoll: Float = 30 * .pi / 180
        var minLandmarkConfidence: Float = 0.5

        static let frontal = Limits()
        /// Liveness challenges ask for a turned head, so pose is judged by ChallengeManager.
        static let challenge = Limits(maxYaw: 60 * .pi / 180, maxPitch: 45 * .pi / 180)
    }

    var limits = Limits.frontal

    /// Cheapest checks first so the caller can skip landmarks/capture quality when they fail.
    func preliminaryVerdict(for sample: FaceSample) -> QualityVerdict? {
        switch sample.faceCount {
        case 0: return sample.luminance < limits.minLuminance ? .tooDark : .noFace
        case 1: break
        default: return .multipleFaces
        }
        if sample.boundingBox.width < limits.minFaceWidth || sample.boundingBox.height < limits.minFaceHeight { return .tooSmall }
        if sample.luminance < limits.minLuminance { return .tooDark }
        if exceeds(sample.yaw, limits.maxYaw) || exceeds(sample.pitch, limits.maxPitch) || exceeds(sample.roll, limits.maxRoll) {
            return .offAngle
        }
        if sample.sharpness < limits.minSharpness { return .blurred }
        return nil
    }

    func verdict(for sample: FaceSample, landmarks: LandmarkEvidence?) -> QualityVerdict {
        if let early = preliminaryVerdict(for: sample) { return early }
        if let score = sample.captureQuality, score < limits.minCaptureQuality { return .blurred }
        // Weak heuristic: Vision still regresses landmarks under partial occlusion, so this only
        // catches obvious cases (hand over mouth, missing regions, low overall confidence).
        guard let landmarks, landmarks.confidence >= limits.minLandmarkConfidence,
              landmarks.hasEyes, landmarks.hasNose, landmarks.hasMouth else { return .occluded }
        return .usable
    }

    private func exceeds(_ angle: Float?, _ limit: Float) -> Bool {
        guard let angle else { return false }
        return abs(angle) > limit
    }
}

// MARK: - Luma statistics (read in place from plane 0, no image copies)

enum LumaStatistics {
    /// Pixel bounds (top-left origin, half-open) of a Vision-normalised rect (bottom-left origin).
    static func pixelBounds(of normalized: CGRect, width: Int, height: Int) -> (x0: Int, x1: Int, y0: Int, y1: Int) {
        let x0 = max(0, min(width - 1, Int(normalized.minX * CGFloat(width))))
        let x1 = max(x0 + 1, min(width, Int(normalized.maxX * CGFloat(width))))
        let y0 = max(0, min(height - 1, Int((1 - normalized.maxY) * CGFloat(height))))
        let y1 = max(y0 + 1, min(height, Int((1 - normalized.minY) * CGFloat(height))))
        return (x0, x1, y0, y1)
    }

    /// Mean luma of the ROI, sampled on a sparse grid. 0 for non-planar buffers.
    static func luminance(_ buffer: CVPixelBuffer, in roi: CGRect) -> Double {
        withLuma(buffer, roi) { bytes, row, b in
            let step = max(1, min(b.x1 - b.x0, b.y1 - b.y0) / 32)
            var sum = 0, count = 0
            for y in stride(from: b.y0, to: b.y1, by: step) {
                for x in stride(from: b.x0, to: b.x1, by: step) { sum += Int(bytes[y * row + x]); count += 1 }
            }
            return count > 0 ? Double(sum) / Double(count) : 0
        }
    }

    /// Variance of a 4-neighbour Laplacian on a ≤ ~64×64 sampling grid of the ROI
    /// (neighbours taken at the grid step, i.e. a cheap downsample). 0 for non-planar buffers.
    static func sharpness(_ buffer: CVPixelBuffer, in roi: CGRect) -> Double {
        withLuma(buffer, roi) { bytes, row, b in
            let step = max(1, min(b.x1 - b.x0, b.y1 - b.y0) / 64)
            var sum = 0.0, squares = 0.0, count = 0.0
            for y in stride(from: b.y0 + step, to: b.y1 - step, by: step) {
                for x in stride(from: b.x0 + step, to: b.x1 - step, by: step) {
                    let center = 4 * Int(bytes[y * row + x])
                    let neighbours = Int(bytes[y * row + x - step]) + Int(bytes[y * row + x + step])
                        + Int(bytes[(y - step) * row + x]) + Int(bytes[(y + step) * row + x])
                    let value = Double(center - neighbours)
                    sum += value; squares += value * value; count += 1
                }
            }
            guard count > 0 else { return 0 }
            let mean = sum / count
            return max(0, squares / count - mean * mean)
        }
    }

    private static func withLuma(_ buffer: CVPixelBuffer, _ roi: CGRect,
                                 _ body: (UnsafePointer<UInt8>, Int, (x0: Int, x1: Int, y0: Int, y1: Int)) -> Double) -> Double {
        guard CVPixelBufferIsPlanar(buffer), CVPixelBufferGetPlaneCount(buffer) > 0 else { return 0 }
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddressOfPlane(buffer, 0) else { return 0 }
        let width = CVPixelBufferGetWidthOfPlane(buffer, 0), height = CVPixelBufferGetHeightOfPlane(buffer, 0)
        guard width > 0, height > 0 else { return 0 }
        return body(base.assumingMemoryBound(to: UInt8.self), CVPixelBufferGetBytesPerRowOfPlane(buffer, 0),
                    pixelBounds(of: roi, width: width, height: height))
    }
}
