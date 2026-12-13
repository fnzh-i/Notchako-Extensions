import CoreGraphics
import CoreVideo
import Foundation
import Testing
import Vision
@testable import NotchWhoEngine

/// Pure geometry, luma statistics and quality rules. Never opens the camera.
struct VisionTests {
    // MARK: Similarity transform

    private func close(_ a: Double, _ b: Double, _ tolerance: Double = 1e-6) -> Bool { abs(a - b) <= tolerance }

    @Test func identityTransformIsRecovered() throws {
        let points = FaceAlignment.template(width: 112, height: 112)
        let t = try #require(FaceAlignment.estimateSimilarity(from: points, to: points))
        #expect(close(t.a, 1) && close(t.b, 0) && close(t.tx, 0) && close(t.ty, 0))
    }

    @Test func rotationScaleAndTranslationAreRecovered() throws {
        let truth = FaceAlignment.Similarity(a: 1.7 * cos(0.4), b: 1.7 * sin(0.4), tx: -31, ty: 12.5)
        let source = FaceAlignment.arcFaceTemplate
        let target = source.map(truth.apply)
        let t = try #require(FaceAlignment.estimateSimilarity(from: source, to: target))
        #expect(close(t.scale, 1.7) && close(t.rotation, 0.4))
        #expect(close(t.tx, -31) && close(t.ty, 12.5))
        for (s, d) in zip(source, target) {
            let p = t.apply(s)
            #expect(close(p.x, d.x, 1e-6) && close(p.y, d.y, 1e-6))
        }
    }

    @Test func degenerateInputsHaveNoTransform() {
        let p = CGPoint(x: 3, y: 4)
        #expect(FaceAlignment.estimateSimilarity(from: [p, p], to: [p, p]) == nil)
        #expect(FaceAlignment.estimateSimilarity(from: [p], to: [p]) == nil)
        #expect(FaceAlignment.estimateSimilarity(from: [p, .zero], to: [p]) == nil)
    }

    @Test func templateScalesAndFlipsToBottomLeftOrigin() {
        let t = FaceAlignment.template(width: 224, height: 224)
        #expect(close(t[0].x, 38.2946 * 2, 1e-9))
        #expect(close(t[0].y, 224 - 51.6963 * 2, 1e-9))
        #expect(t[3].y < t[0].y)   // mouth sits below the eyes once flipped
    }

    @Test func fivePointsAreOrderedAlongTheEyeAxis() {
        let ordered = FaceAlignment.orderedFivePoints(eyes: (CGPoint(x: 80, y: 100), CGPoint(x: 40, y: 100)),
                                                      nose: CGPoint(x: 60, y: 80),
                                                      mouth: (CGPoint(x: 75, y: 60), CGPoint(x: 45, y: 60)))
        #expect(ordered == [CGPoint(x: 40, y: 100), CGPoint(x: 80, y: 100), CGPoint(x: 60, y: 80),
                            CGPoint(x: 45, y: 60), CGPoint(x: 75, y: 60)])
    }

    // MARK: Crop rectangles

    @Test func squareCropIsCenteredAndScaled() {
        let crop = FaceAlignment.squareCrop(around: CGRect(x: 200, y: 150, width: 100, height: 120), scale: 1.5,
                                            imageSize: CGSize(width: 640, height: 480))
        #expect(crop == CGRect(x: 160, y: 120, width: 180, height: 180))
    }

    @Test func squareCropIsShiftedInsideTheImage() {
        let size = CGSize(width: 640, height: 480)
        let corner = FaceAlignment.squareCrop(around: CGRect(x: 0, y: 0, width: 80, height: 80), scale: 2, imageSize: size)
        #expect(corner == CGRect(x: 0, y: 0, width: 160, height: 160))
        let far = FaceAlignment.squareCrop(around: CGRect(x: 600, y: 440, width: 40, height: 40), scale: 3, imageSize: size)
        #expect(far == CGRect(x: 520, y: 360, width: 120, height: 120))
    }

    @Test func oversizedSquareCropShrinksToTheShortSide() {
        let crop = FaceAlignment.squareCrop(around: CGRect(x: 200, y: 100, width: 300, height: 300), scale: 4,
                                            imageSize: CGSize(width: 640, height: 480))
        #expect(crop == CGRect(x: 110, y: 0, width: 480, height: 480))
    }

    @Test func normalizedRectMapsToTopLeftPixelRows() {
        let b = LumaStatistics.pixelBounds(of: CGRect(x: 0.25, y: 0.5, width: 0.5, height: 0.25), width: 640, height: 480)
        #expect(b.x0 == 160 && b.x1 == 480 && b.y0 == 120 && b.y1 == 240)
        let clamped = LumaStatistics.pixelBounds(of: CGRect(x: -0.5, y: -0.5, width: 2, height: 2), width: 64, height: 48)
        #expect(clamped.x0 == 0 && clamped.x1 == 64 && clamped.y0 == 0 && clamped.y1 == 48)
    }

    // MARK: Luma statistics on synthetic 420f buffers

    private func lumaBuffer(width: Int = 64, height: Int = 64, _ value: (Int, Int) -> UInt8) throws -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_420YpCbCr8BiPlanarFullRange, nil, &buffer)
        let pixels = try #require(buffer)
        CVPixelBufferLockBaseAddress(pixels, [])
        defer { CVPixelBufferUnlockBaseAddress(pixels, []) }
        let base = try #require(CVPixelBufferGetBaseAddressOfPlane(pixels, 0)).assumingMemoryBound(to: UInt8.self)
        let row = CVPixelBufferGetBytesPerRowOfPlane(pixels, 0)
        for y in 0..<height { for x in 0..<width { base[y * row + x] = value(x, y) } }
        return pixels
    }

    private let whole = CGRect(x: 0, y: 0, width: 1, height: 1)

    @Test func flatFrameHasExactLuminanceAndNoSharpness() throws {
        let flat = try lumaBuffer { _, _ in 90 }
        #expect(LumaStatistics.luminance(flat, in: whole) == 90)
        #expect(LumaStatistics.sharpness(flat, in: whole) == 0)
    }

    @Test func checkerboardIsSharpAndMidGrey() throws {
        let checker = try lumaBuffer { x, y in (x / 4 + y / 4) % 2 == 0 ? 0 : 200 }
        #expect(abs(LumaStatistics.luminance(checker, in: whole) - 100) < 5)
        #expect(LumaStatistics.sharpness(checker, in: whole) > FaceQualityEvaluator.Limits.frontal.minSharpness * 10)
    }

    @Test func luminanceOnlyReadsTheFaceRegion() throws {
        // Bright top half in buffer rows = top half of the image = Vision y ∈ [0.5, 1].
        let split = try lumaBuffer { _, y in y < 32 ? 220 : 10 }
        #expect(LumaStatistics.luminance(split, in: CGRect(x: 0, y: 0.5, width: 1, height: 0.5)) == 220)
        #expect(LumaStatistics.luminance(split, in: CGRect(x: 0, y: 0, width: 1, height: 0.5)) == 10)
    }

    @Test func nonPlanarBuffersReportZero() throws {
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(nil, 8, 8, kCVPixelFormatType_32BGRA, nil, &buffer)
        let bgra = try #require(buffer)
        #expect(LumaStatistics.luminance(bgra, in: whole) == 0)
        #expect(LumaStatistics.sharpness(bgra, in: whole) == 0)
    }

    @Test func boundingBoxCropRendersModelSizedBGRA() throws {
        let frame = try lumaBuffer(width: 640, height: 480) { x, _ in UInt8(x % 256) }
        let face = VNFaceObservation(boundingBox: CGRect(x: 0.4, y: 0.4, width: 0.2, height: 0.25))
        let config = PreprocessingConfiguration(width: 80, height: 80, alignment: .scaledBoundingBox, cropScale: 2.7,
                                                channelOrder: .rgb, mean: [0, 0, 0], scale: [1, 1, 1])
        let crop = try #require(FaceAlignment().crop(frame, face: face, configuration: config))
        #expect(CVPixelBufferGetWidth(crop) == 80 && CVPixelBufferGetHeight(crop) == 80)
        #expect(CVPixelBufferGetPixelFormatType(crop) == kCVPixelFormatType_32BGRA)
        // Five-point alignment needs landmarks; a bare rectangle must not produce a crop.
        let aligned = PreprocessingConfiguration(width: 112, height: 112, alignment: .fivePointSimilarity,
                                                 channelOrder: .rgb, mean: [0, 0, 0], scale: [1, 1, 1])
        #expect(FaceAlignment().crop(frame, face: face, configuration: aligned) == nil)
    }

    // MARK: Quality verdicts

    private func sample(faces: Int = 1, box: CGRect = CGRect(x: 0.3, y: 0.3, width: 0.3, height: 0.4),
                        yaw: Float? = 0, pitch: Float? = 0, roll: Float? = 0, quality: Float? = 0.7,
                        luminance: Double = 120, sharpness: Double = 80) -> FaceSample {
        FaceSample(timestamp: 1, faceCount: faces, boundingBox: box, yaw: yaw, pitch: pitch, roll: roll,
                   captureQuality: quality, luminance: luminance, sharpness: sharpness)
    }

    private let landmarks = LandmarkEvidence(confidence: 0.9, hasEyes: true, hasNose: true, hasMouth: true)

    @Test func goodFrameIsUsable() {
        #expect(FaceQualityEvaluator().verdict(for: sample(), landmarks: landmarks) == .usable)
    }

    @Test func faceCountAndDarknessVerdicts() {
        let evaluator = FaceQualityEvaluator()
        #expect(evaluator.verdict(for: sample(faces: 0), landmarks: nil) == .noFace)
        #expect(evaluator.verdict(for: sample(faces: 0, luminance: 10), landmarks: nil) == .tooDark)
        #expect(evaluator.verdict(for: sample(faces: 2), landmarks: landmarks) == .multipleFaces)
        #expect(evaluator.verdict(for: sample(luminance: 39), landmarks: landmarks) == .tooDark)
        #expect(evaluator.verdict(for: sample(luminance: 40), landmarks: landmarks) == .usable)
    }

    @Test func sizeSharpnessAndCaptureQualityVerdicts() {
        let evaluator = FaceQualityEvaluator()
        #expect(evaluator.verdict(for: sample(box: CGRect(x: 0.4, y: 0.4, width: 0.14, height: 0.3)), landmarks: landmarks) == .tooSmall)
        #expect(evaluator.verdict(for: sample(sharpness: 3), landmarks: landmarks) == .blurred)
        #expect(evaluator.verdict(for: sample(quality: 0.1), landmarks: landmarks) == .blurred)
        #expect(evaluator.verdict(for: sample(quality: nil), landmarks: landmarks) == .usable)
    }

    @Test func poseLimitsAreParameters() {
        let turned = sample(yaw: 40 * .pi / 180)
        #expect(FaceQualityEvaluator().verdict(for: turned, landmarks: landmarks) == .offAngle)
        #expect(FaceQualityEvaluator(limits: .challenge).verdict(for: turned, landmarks: landmarks) == .usable)
        #expect(FaceQualityEvaluator().verdict(for: sample(pitch: -0.6), landmarks: landmarks) == .offAngle)
        #expect(FaceQualityEvaluator().verdict(for: sample(yaw: nil, pitch: nil, roll: nil), landmarks: landmarks) == .usable)
    }

    @Test func missingOrWeakLandmarksAreOccluded() {
        let evaluator = FaceQualityEvaluator()
        #expect(evaluator.verdict(for: sample(), landmarks: nil) == .occluded)
        #expect(evaluator.verdict(for: sample(), landmarks: LandmarkEvidence(confidence: 0.2, hasEyes: true, hasNose: true, hasMouth: true)) == .occluded)
        #expect(evaluator.verdict(for: sample(), landmarks: LandmarkEvidence(confidence: 0.9, hasEyes: true, hasNose: true, hasMouth: false)) == .occluded)
    }

    @Test func preliminaryVerdictSkipsExpensiveWorkOnlyWhenFailing() {
        #expect(FaceQualityEvaluator().preliminaryVerdict(for: sample()) == nil)
        #expect(FaceQualityEvaluator().preliminaryVerdict(for: sample(faces: 3)) == .multipleFaces)
    }

    // MARK: Frame admission

    @Test func throttleFollowsModePowerAndThermalState() {
        let normal = FrameProcessor.Conditions(lowPower: false, thermal: .nominal)
        #expect(FrameProcessor.interval(for: .balanced, conditions: normal) == 0.1)
        #expect(FrameProcessor.interval(for: .efficient, conditions: normal) == 0.2)
        #expect(FrameProcessor.interval(for: .balanced, conditions: .init(lowPower: true, thermal: .fair)) == 0.2)
        #expect(FrameProcessor.interval(for: .balanced, conditions: .init(lowPower: false, thermal: .serious)) == 0.2)
        #expect(FrameProcessor.interval(for: .balanced, conditions: .init(lowPower: false, thermal: .critical)) == nil)
    }

    @Test func admitsOneFrameInFlightAtTheInferenceRate() {
        let processor = FrameProcessor(mode: .balanced) { .init(lowPower: false, thermal: .nominal) }
        #expect(processor.admit(at: 10) == .accept)
        #expect(processor.admit(at: 10.5) == .skip)      // previous frame still in flight
        processor.complete()
        #expect(processor.admit(at: 10.05) == .skip)     // faster than 10 fps
        #expect(processor.admit(at: 10.1) == .accept)
        processor.complete()
        processor.reset()
        #expect(processor.admit(at: 0) == .accept)
    }

    @Test func criticalThermalStateStopsAdmission() {
        let processor = FrameProcessor(mode: .efficient) { .init(lowPower: false, thermal: .critical) }
        #expect(processor.admit(at: 1) == .stop)
    }
}
