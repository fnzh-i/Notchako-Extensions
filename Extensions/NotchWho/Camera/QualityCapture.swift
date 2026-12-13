import AVFoundation
import Foundation
import Vision

/// A short-lived capture worker. All session and Vision state belongs to one queue.
final class QualityCapture: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    struct Update: Sendable {
        let sequence: Int
        let state: NotchWhoState
        let observations: Int
        let summary: String
        let finished: Bool
    }

    private let queue = DispatchQueue(label: "dev.fnsh.notchwho.capture", qos: .userInitiated)
    private let session = AVCaptureSession()
    private var output: AVCaptureVideoDataOutput?
    private var deadline: DispatchSourceTimer?
    private var observers: [NSObjectProtocol] = []
    private var update: (@Sendable (Update) -> Void)?
    private var finished = false
    private var lastFrame: TimeInterval = -.infinity
    private var validObservations = 0
    private var started: TimeInterval = 0
    private var updateSequence = 0

    func start(update: @escaping @Sendable (Update) -> Void) {
        queue.async { [self] in
            guard !finished else { return }
            self.update = update
            started = ProcessInfo.processInfo.systemUptime
            guard ProcessInfo.processInfo.thermalState != .critical else {
                finish(.cameraUnavailable, "Camera quality checks pause under critical thermal pressure.")
                return
            }
            // Never silently select an external or Continuity camera for biometric work.
            let devices = AVCaptureDevice.DiscoverySession(deviceTypes: [.builtInWideAngleCamera], mediaType: .video, position: .unspecified).devices
            guard let device = devices.first, !device.isInUseByAnotherApplication,
                  let input = try? AVCaptureDeviceInput(device: device) else {
                finish(.cameraUnavailable, "The built-in camera is unavailable or in use.")
                return
            }
            session.beginConfiguration()
            guard session.canSetSessionPreset(.vga640x480), session.canAddInput(input) else {
                session.commitConfiguration()
                finish(.cameraUnavailable, "The camera does not support bounded 640 × 480 capture.")
                return
            }
            session.sessionPreset = .vga640x480
            session.addInput(input)
            let video = AVCaptureVideoDataOutput()
            video.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange]
            video.alwaysDiscardsLateVideoFrames = true
            video.setSampleBufferDelegate(self, queue: queue)
            guard session.canAddOutput(video) else {
                session.commitConfiguration()
                finish(.cameraUnavailable, "A camera frame output could not be configured.")
                return
            }
            session.addOutput(video)
            output = video
            session.commitConfiguration()
            let center = NotificationCenter.default
            for name in [AVCaptureSession.runtimeErrorNotification, AVCaptureSession.wasInterruptedNotification] {
                observers.append(center.addObserver(forName: name, object: session, queue: nil) { [weak self] _ in
                    guard let self else { return }
                    self.queue.async { self.finish(.cameraUnavailable, "Camera capture was interrupted.") }
                })
            }
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now() + 8)
            timer.setEventHandler { [weak self] in
                self?.finish(.manualAuthenticationRequired, "The eight-second quality check ended. Facial identity and liveness were not verified.")
            }
            deadline = timer
            timer.resume()
            session.startRunning()
            guard session.isRunning else {
                finish(.cameraUnavailable, "The camera could not start.")
                return
            }
            emit(.scanning, "Center your face. No image or recording is stored.")
        }
    }

    /// Completion runs only after stopRunning and input/output removal finish.
    func stop(completion: @escaping @Sendable () -> Void = {}) {
        queue.async { [self] in
            finished = true
            tearDown()
            completion()
        }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard !finished else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if now - started >= 8 {
            finish(.manualAuthenticationRequired, "The eight-second quality check ended without identity verification.")
            return
        }
        if ProcessInfo.processInfo.thermalState == .critical {
            finish(.cameraUnavailable, "The quality check stopped because of thermal pressure.")
            return
        }
        let constrained = ProcessInfo.processInfo.isLowPowerModeEnabled || ProcessInfo.processInfo.thermalState == .serious
        guard now - lastFrame >= (constrained ? 0.5 : 0.2),
              let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        lastFrame = now
        autoreleasepool {
            do {
                let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: .up)
                let detection = VNDetectFaceRectanglesRequest()
                try handler.perform([detection])
                let faces = detection.results ?? []
                guard faces.count == 1 else {
                    validObservations = 0
                    emit(faces.isEmpty ? .noFace : .multipleFaces, faces.isEmpty ? "Center one face in the built-in camera." : "Multiple faces are excluded from this quality check.")
                    return
                }
                let face = faces[0]
                guard LumaStatistics.luminance(pixelBuffer, in: face.boundingBox) >= 40 else {
                    validObservations = 0
                    emit(.poorLighting, "Improve the light on your face. This is only a capture-quality signal.")
                    return
                }
                let quality = VNDetectFaceCaptureQualityRequest()
                quality.inputFaceObservations = faces
                try handler.perform([quality])
                guard let score = quality.results?.first?.faceCaptureQuality, score >= 0.5,
                      face.boundingBox.width >= 0.15, face.boundingBox.height >= 0.2 else {
                    validObservations = 0
                    emit(.scanning, "Move closer, look toward the camera, and hold still.")
                    return
                }
                validObservations += 1
                if validObservations >= 3 {
                    finish(.qualityReady, "Three usable observations. Quality is not proof of identity or liveness; no facial profile was created.")
                } else {
                    emit(.assessing, "Usable observation \(validObservations) of 3. Hold still.")
                }
            } catch {
                finish(.manualAuthenticationRequired, "Capture analysis failed. Use native authentication.")
            }
        }
    }

    private func emit(_ state: NotchWhoState, _ summary: String) {
        updateSequence += 1
        update?(Update(sequence: updateSequence, state: state, observations: validObservations, summary: summary, finished: false))
    }

    private func finish(_ state: NotchWhoState, _ summary: String) {
        guard !finished else { return }
        finished = true
        let callback = update
        tearDown()
        updateSequence += 1
        callback?(Update(sequence: updateSequence, state: state, observations: validObservations, summary: summary, finished: true))
    }

    private func tearDown() {
        deadline?.cancel()
        deadline = nil
        for token in observers { NotificationCenter.default.removeObserver(token) }
        observers.removeAll()
        output?.setSampleBufferDelegate(nil, queue: nil)
        if session.isRunning { session.stopRunning() }
        session.beginConfiguration()
        for output in session.outputs { session.removeOutput(output) }
        for input in session.inputs { session.removeInput(input) }
        session.commitConfiguration()
        output = nil
        update = nil
    }
}
