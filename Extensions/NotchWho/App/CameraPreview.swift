import AppKit
import AVFoundation
import SwiftUI

/// Shows the camera feed using Apple's preview layer (GPU-composited, no frame copying).
struct CameraPreview: NSViewRepresentable {
    let session: AVCaptureSession
    let isRunning: Bool

    func makeNSView(context: Context) -> PreviewView { PreviewView(session: session) }
    func updateNSView(_ view: PreviewView, context: Context) { view.normalizeMirroring() }
}

final class PreviewView: NSView {
    private let preview: AVCaptureVideoPreviewLayer

    init(session: AVCaptureSession) {
        preview = AVCaptureVideoPreviewLayer(session: session)
        super.init(frame: .zero)
        preview.videoGravity = .resizeAspectFill
        layer = preview          // layer-hosting view
        wantsLayer = true
    }

    required init?(coder: NSCoder) { nil }

    /// Turn off the system's automatic mirroring so the view's own flip is the
    /// only thing that decides whether the picture is mirrored.
    func normalizeMirroring() {
        guard let c = preview.connection, c.isVideoMirroringSupported else { return }
        c.automaticallyAdjustsVideoMirroring = false
        c.isVideoMirrored = false
    }

    override func layout() {
        super.layout()
        normalizeMirroring()
    }
}
