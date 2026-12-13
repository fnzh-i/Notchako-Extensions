import AVFoundation
import Foundation
import NotchakoExtensionKit

/// Camera access, as macOS sees it for NotchWho. Injected so tests never ask
/// macOS anything.
public protocol CameraAuthorizing: Sendable {
    /// The current answer. Never shows a prompt.
    func status() -> ExtensionPermissionStatus
    /// Shows the macOS camera prompt in NotchWho's own name when it was never
    /// asked; otherwise returns the stored answer.
    func requestAccess() async -> Bool
}

/// The real camera authorization, through AVFoundation.
public struct SystemCameraAuthorization: CameraAuthorizing {
    public init() {}

    public func status() -> ExtensionPermissionStatus {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: .granted
        case .denied: .denied
        case .restricted: .restricted
        case .notDetermined: .notDetermined
        @unknown default: .unknown
        }
    }

    public func requestAccess() async -> Bool {
        await AVCaptureDevice.requestAccess(for: .video)
    }
}
