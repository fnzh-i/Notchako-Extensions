import CoreVideo
import Foundation
import Vision

/// Apple Vision face detection with reused request objects. Not thread-safe: use from
/// one queue (the camera queue) only.
final class FaceDetector {
    struct Detection {
        let faces: [VNFaceObservation]
        /// Rectangles revision 3 reports yaw/pitch/roll (radians).
        var face: VNFaceObservation? { faces.count == 1 ? faces[0] : nil }
    }

    struct Details {
        /// Same face with landmarks attached (nil if Vision found none).
        let landmarks: VNFaceObservation?
        let captureQuality: Float?
    }

    private let handler = VNSequenceRequestHandler()
    private let rectangles = VNDetectFaceRectanglesRequest()
    private let landmarks = VNDetectFaceLandmarksRequest()
    private let quality = VNDetectFaceCaptureQualityRequest()

    init() {
        rectangles.revision = VNDetectFaceRectanglesRequestRevision3
        landmarks.revision = VNDetectFaceLandmarksRequestRevision3
        quality.revision = VNDetectFaceCaptureQualityRequestRevision3
    }

    func detect(in buffer: CVPixelBuffer) throws -> Detection {
        try handler.perform([rectangles], on: buffer, orientation: .up)
        return Detection(faces: rectangles.results ?? [])
    }

    /// Landmarks and capture quality for one already-detected face (skipped for frames
    /// that fail the cheap checks).
    func details(for face: VNFaceObservation, in buffer: CVPixelBuffer) throws -> Details {
        landmarks.inputFaceObservations = [face]
        quality.inputFaceObservations = [face]
        defer { landmarks.inputFaceObservations = nil; quality.inputFaceObservations = nil }
        try handler.perform([landmarks, quality], on: buffer, orientation: .up)
        return Details(landmarks: landmarks.results?.first, captureQuality: quality.results?.first?.faceCaptureQuality)
    }

    static func evidence(from observation: VNFaceObservation?) -> LandmarkEvidence? {
        guard let marks = observation?.landmarks else { return nil }
        func present(_ region: VNFaceLandmarkRegion2D?) -> Bool { (region?.pointCount ?? 0) > 0 }
        return LandmarkEvidence(confidence: marks.confidence,
                                hasEyes: present(marks.leftEye) && present(marks.rightEye),
                                hasNose: present(marks.nose) || present(marks.noseCrest),
                                hasMouth: present(marks.outerLips))
    }
}
