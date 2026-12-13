import CoreGraphics
import CoreImage
import CoreVideo
import Foundation
import Vision

/// Produces model-sized face crops. Geometry is pure and testable; rendering reuses one
/// CIContext and a pixel-buffer pool per output size. Channel order and normalisation
/// belong to the model provider, so crops are plain 32BGRA.
///
/// Coordinates: pixels with a bottom-left origin (Vision and Core Image agree on this).
final class FaceAlignment {
    /// 2D similarity transform: p' = [a −b; b a]·p + (tx, ty).
    struct Similarity: Equatable {
        var a: Double, b: Double, tx: Double, ty: Double
        var scale: Double { (a * a + b * b).squareRoot() }
        var rotation: Double { atan2(b, a) }
        var affine: CGAffineTransform { CGAffineTransform(a: a, b: b, c: -b, d: a, tx: tx, ty: ty) }
        func apply(_ p: CGPoint) -> CGPoint {
            CGPoint(x: a * p.x - b * p.y + tx, y: b * p.x + a * p.y + ty)
        }
    }

    /// Standard ArcFace 112×112 landmarks (top-left origin): eyes, nose tip, mouth corners,
    /// image-left before image-right.
    static let arcFaceTemplate: [CGPoint] = [
        CGPoint(x: 38.2946, y: 51.6963), CGPoint(x: 73.5318, y: 51.5014), CGPoint(x: 56.0252, y: 71.7366),
        CGPoint(x: 41.5493, y: 92.3655), CGPoint(x: 70.7299, y: 92.2041),
    ]

    /// The template scaled to `width`×`height` and flipped to a bottom-left origin.
    static func template(width: Int, height: Int) -> [CGPoint] {
        let sx = Double(width) / 112, sy = Double(height) / 112
        return arcFaceTemplate.map { CGPoint(x: $0.x * sx, y: Double(height) - $0.y * sy) }
    }

    /// Least-squares similarity (Umeyama without reflection) mapping `source` onto `destination`.
    static func estimateSimilarity(from source: [CGPoint], to destination: [CGPoint]) -> Similarity? {
        guard source.count == destination.count, source.count >= 2 else { return nil }
        let n = Double(source.count)
        let ms = source.reduce(CGPoint.zero) { CGPoint(x: $0.x + $1.x / n, y: $0.y + $1.y / n) }
        let md = destination.reduce(CGPoint.zero) { CGPoint(x: $0.x + $1.x / n, y: $0.y + $1.y / n) }
        var dot = 0.0, cross = 0.0, norm = 0.0
        for (s, d) in zip(source, destination) {
            let px = s.x - ms.x, py = s.y - ms.y, qx = d.x - md.x, qy = d.y - md.y
            dot += px * qx + py * qy
            cross += px * qy - py * qx
            norm += px * px + py * py
        }
        guard norm > 1e-9 else { return nil }
        let a = dot / norm, b = cross / norm
        return Similarity(a: a, b: b, tx: md.x - (a * ms.x - b * ms.y), ty: md.y - (b * ms.x + a * ms.y))
    }

    /// Square crop around `face` × `scale`, shrunk to fit and then shifted inside the image.
    static func squareCrop(around face: CGRect, scale: Double, imageSize: CGSize) -> CGRect {
        let side = min(max(face.width, face.height) * max(scale, 0), imageSize.width, imageSize.height)
        let x = min(max(face.midX - side / 2, 0), imageSize.width - side)
        let y = min(max(face.midY - side / 2, 0), imageSize.height - side)
        return CGRect(x: x, y: y, width: side, height: side)
    }

    /// Orders five raw points (two eyes, nose tip, two mouth corners) into template order
    /// using the eye axis, so moderate roll does not swap sides.
    static func orderedFivePoints(eyes: (CGPoint, CGPoint), nose: CGPoint, mouth: (CGPoint, CGPoint)) -> [CGPoint] {
        let (left, right) = eyes.0.x <= eyes.1.x ? eyes : (eyes.1, eyes.0)
        let axis = CGPoint(x: right.x - left.x, y: right.y - left.y)
        func along(_ p: CGPoint) -> Double { p.x * axis.x + p.y * axis.y }
        let (m0, m1) = along(mouth.0) <= along(mouth.1) ? mouth : (mouth.1, mouth.0)
        return [left, right, nose, m0, m1]
    }

    /// Five landmark points in image pixels (bottom-left origin), or nil if any region is missing.
    static func fivePoints(_ observation: VNFaceObservation, imageSize: CGSize) -> [CGPoint]? {
        guard let marks = observation.landmarks,
              let leftEye = center(marks.leftPupil, imageSize) ?? center(marks.leftEye, imageSize),
              let rightEye = center(marks.rightPupil, imageSize) ?? center(marks.rightEye, imageSize),
              let lips = marks.outerLips?.pointsInImage(imageSize: imageSize), lips.count >= 2,
              let nosePoints = (marks.noseCrest ?? marks.nose)?.pointsInImage(imageSize: imageSize), !nosePoints.isEmpty
        else { return nil }
        // Nose tip: the crest point furthest from the eyes along the face's down axis.
        let eyeMid = CGPoint(x: (leftEye.x + rightEye.x) / 2, y: (leftEye.y + rightEye.y) / 2)
        let lipMid = CGPoint(x: lips.map(\.x).reduce(0, +) / Double(lips.count), y: lips.map(\.y).reduce(0, +) / Double(lips.count))
        let down = CGPoint(x: lipMid.x - eyeMid.x, y: lipMid.y - eyeMid.y)
        let nose = nosePoints.max { project($0, eyeMid, down) < project($1, eyeMid, down) }!
        // Mouth corners: outer-lip extremes along the eye axis.
        let across = CGPoint(x: rightEye.x - leftEye.x, y: rightEye.y - leftEye.y)
        let corners = (lips.min { project($0, eyeMid, across) < project($1, eyeMid, across) }!,
                       lips.max { project($0, eyeMid, across) < project($1, eyeMid, across) }!)
        return orderedFivePoints(eyes: (leftEye, rightEye), nose: nose, mouth: corners)
    }

    private static func project(_ p: CGPoint, _ origin: CGPoint, _ axis: CGPoint) -> Double {
        (p.x - origin.x) * axis.x + (p.y - origin.y) * axis.y
    }

    private static func center(_ region: VNFaceLandmarkRegion2D?, _ size: CGSize) -> CGPoint? {
        guard let points = region?.pointsInImage(imageSize: size), !points.isEmpty else { return nil }
        let n = Double(points.count)
        return points.reduce(.zero) { CGPoint(x: $0.x + $1.x / n, y: $0.y + $1.y / n) }
    }

    // MARK: - Rendering

    private let context = CIContext(options: [.cacheIntermediates: false, .name: "NotchWho.alignment"])
    private var pools: [Int: CVPixelBufferPool] = [:]
    private let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!

    /// Crop for `configuration`, or nil when the geometry cannot be computed.
    func crop(_ buffer: CVPixelBuffer, face: VNFaceObservation, configuration: PreprocessingConfiguration) -> CVPixelBuffer? {
        let size = CGSize(width: CVPixelBufferGetWidth(buffer), height: CVPixelBufferGetHeight(buffer))
        let box = VNImageRectForNormalizedRect(face.boundingBox, Int(size.width), Int(size.height))
        let image = CIImage(cvPixelBuffer: buffer)
        let transform: CGAffineTransform
        let roi: CGRect
        switch configuration.alignment {
        case .fivePointSimilarity:
            guard let points = Self.fivePoints(face, imageSize: size),
                  let similarity = Self.estimateSimilarity(from: points, to: Self.template(width: configuration.width, height: configuration.height))
            else { return nil }
            transform = similarity.affine
            // Generous ROI so the warp never reads beyond the face neighbourhood.
            roi = Self.squareCrop(around: box, scale: 2, imageSize: size)
        case .scaledBoundingBox:
            roi = Self.squareCrop(around: box, scale: configuration.cropScale, imageSize: size)
            guard roi.width >= 1 else { return nil }
            transform = CGAffineTransform(translationX: -roi.minX, y: -roi.minY)
                .concatenating(CGAffineTransform(scaleX: CGFloat(configuration.width) / roi.width,
                                                 y: CGFloat(configuration.height) / roi.height))
        }
        guard let output = makeBuffer(width: configuration.width, height: configuration.height) else { return nil }
        let warped = image.cropped(to: roi).transformed(by: transform, highQualityDownsample: true)
        let target = CGRect(x: 0, y: 0, width: configuration.width, height: configuration.height)
        // Anything outside the ROI renders black rather than stale pool contents.
        context.render(warped.composited(over: CIImage(color: .black).cropped(to: target)), to: output, bounds: target, colorSpace: colorSpace)
        return output
    }

    private func makeBuffer(width: Int, height: Int) -> CVPixelBuffer? {
        guard width > 0, height > 0, width <= 1024, height <= 1024 else { return nil }
        let key = width << 16 | height
        if pools[key] == nil {
            let attributes: [String: Any] = [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height,
                kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
            ]
            var pool: CVPixelBufferPool?
            CVPixelBufferPoolCreate(nil, [kCVPixelBufferPoolMinimumBufferCountKey: 1] as CFDictionary, attributes as CFDictionary, &pool)
            pools[key] = pool
        }
        guard let pool = pools[key] else { return nil }
        var buffer: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
        return buffer
    }
}
