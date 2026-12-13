import AVFoundation
import Foundation

/// Event-driven built-in camera for one explicit NotchWho session.
///
/// - Built-in camera only: Continuity, external and virtual cameras are refused for
///   biometric work because their frames cannot be attributed to this Mac's sensor.
/// - 640×480 (1280×720 only when VGA is unsupported), ≤ `fps`, 420f, no audio, no
///   recording, late frames discarded so at most one frame is ever queued.
/// - All session state and callbacks live on one private serial queue.
final class CameraManager: NSObject, FrameSource, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    /// Exposed only for an optional enrollment preview layer. Never reconfigure it.
    let session = AVCaptureSession()

    private let fps: Double
    private let queue = DispatchQueue(label: "dev.fnsh.notchwho.camera", qos: .userInitiated)
    private var output: AVCaptureVideoDataOutput?
    private var observers: [NSObjectProtocol] = []
    private var onFrame: (@Sendable (CVPixelBuffer, TimeInterval) -> Void)?
    private var onEvent: (@Sendable (CameraEvent) -> Void)?
    private var running = false

    init(fps: Double = 15) {
        self.fps = max(1, fps)
        super.init()
    }

    func start(onFrame: @escaping @Sendable (CVPixelBuffer, TimeInterval) -> Void,
               onEvent: @escaping @Sendable (CameraEvent) -> Void) {
        queue.async { [self] in
            guard !running else { return }
            guard ProcessInfo.processInfo.thermalState != .critical else {
                return onEvent(.unavailable(String(localized: "The camera is paused while the Mac is too warm.")))
            }
            guard let device = Self.builtInCamera() else {
                return onEvent(.unavailable(String(localized: "The built-in camera is unavailable or in use.")))
            }
            if let reason = configure(device) {
                tearDown()
                return onEvent(.unavailable(reason))
            }
            self.onFrame = onFrame
            self.onEvent = onEvent
            running = true
            observe()
            session.startRunning()
            guard session.isRunning else {
                tearDown()
                return onEvent(.unavailable(String(localized: "The camera could not start.")))
            }
            onEvent(.started)
        }
    }

    /// Completion runs after `stopRunning` and input/output removal.
    func stop(completion: @escaping @Sendable () -> Void) {
        queue.async { [self] in
            tearDown()
            completion()
        }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard running, let buffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        // Monotonic clock shared with the rest of NotchWho (unaffected by wall-clock changes).
        onFrame?(buffer, ProcessInfo.processInfo.systemUptime)
    }

    // MARK: - Configuration (queue only)

    /// Only a genuine built-in wide-angle camera that no other app is using.
    private static func builtInCamera() -> AVCaptureDevice? {
        AVCaptureDevice.DiscoverySession(deviceTypes: [.builtInWideAngleCamera], mediaType: .video, position: .unspecified)
            .devices
            .first { $0.deviceType == .builtInWideAngleCamera && !$0.isContinuityCamera && !$0.isInUseByAnotherApplication }
    }

    /// Returns a user-facing reason on failure, nil on success.
    private func configure(_ device: AVCaptureDevice) -> String? {
        guard let input = try? AVCaptureDeviceInput(device: device) else {
            return String(localized: "The built-in camera could not be opened.")
        }
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        guard let preset: AVCaptureSession.Preset = [.vga640x480, .hd1280x720].first(where: { device.supportsSessionPreset($0) && session.canSetSessionPreset($0) }),
              session.canAddInput(input) else {
            return String(localized: "The camera does not support bounded capture.")
        }
        session.sessionPreset = preset
        session.addInput(input)
        let video = AVCaptureVideoDataOutput()
        let format = kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
        guard video.availableVideoPixelFormatTypes.contains(format) else {
            return String(localized: "The camera does not offer a supported frame format.")
        }
        video.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: format]
        video.alwaysDiscardsLateVideoFrames = true
        video.setSampleBufferDelegate(self, queue: queue)
        guard session.canAddOutput(video) else {
            video.setSampleBufferDelegate(nil, queue: nil)
            return String(localized: "A camera frame output could not be configured.")
        }
        session.addOutput(video)
        output = video
        limitFrameRate(device)
        return nil
    }

    /// Caps delivery at `fps` where the active format allows it; otherwise keeps the
    /// device default and relies on FrameProcessor throttling.
    private func limitFrameRate(_ device: AVCaptureDevice) {
        guard device.activeFormat.videoSupportedFrameRateRanges.contains(where: { $0.minFrameRate <= fps && fps <= $0.maxFrameRate }),
              (try? device.lockForConfiguration()) != nil else { return }
        device.activeVideoMinFrameDuration = CMTime(value: 1_000, timescale: CMTimeScale((fps * 1_000).rounded()))
        device.unlockForConfiguration()
    }

    private func observe() {
        let center = NotificationCenter.default
        let events: [(Notification.Name, AnyObject?, CameraEvent)] = [
            (AVCaptureSession.runtimeErrorNotification, session, .unavailable(String(localized: "The camera stopped unexpectedly."))),
            (AVCaptureSession.wasInterruptedNotification, session, .interrupted),
            (ProcessInfo.thermalStateDidChangeNotification, nil, .unavailable(String(localized: "The camera is paused while the Mac is too warm."))),
        ]
        for (name, object, event) in events {
            observers.append(center.addObserver(forName: name, object: object, queue: nil) { [weak self] _ in
                guard let self else { return }
                self.queue.async { self.fail(event, thermal: name == ProcessInfo.thermalStateDidChangeNotification) }
            })
        }
    }

    /// Reports once, then stops delivering frames. Critical thermal pressure also
    /// releases the camera immediately instead of waiting for the owner's stop.
    private func fail(_ event: CameraEvent, thermal: Bool) {
        guard running else { return }
        if thermal {
            guard ProcessInfo.processInfo.thermalState == .critical else { return }
            let callback = onEvent
            tearDown()
            callback?(event)
            return
        }
        running = false
        onFrame = nil
        onEvent?(event)
    }

    private func tearDown() {
        running = false
        for token in observers { NotificationCenter.default.removeObserver(token) }
        observers.removeAll()
        output?.setSampleBufferDelegate(nil, queue: nil)
        output = nil
        if session.isRunning { session.stopRunning() }
        session.beginConfiguration()
        for output in session.outputs { session.removeOutput(output) }
        for input in session.inputs { session.removeInput(input) }
        session.commitConfiguration()
        onFrame = nil
        onEvent = nil
    }
}
