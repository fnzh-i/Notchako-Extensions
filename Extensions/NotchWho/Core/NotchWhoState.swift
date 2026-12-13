import Foundation

public enum NotchWhoState: Equatable, Sendable {
    case idle, initializing, scanning, assessing, qualityReady
    case poorLighting, noFace, multipleFaces, cameraUnavailable, permissionDenied
    case manualAuthenticationRequired, nativelyAuthenticated

    public var message: String {
        switch self {
        case .idle: ""
        case .initializing: "Getting ready…"
        case .scanning: "Looking for you…"
        case .assessing: "Checking capture quality…"
        case .qualityReady: "Capture quality checked."
        case .poorLighting: "A little more light."
        case .noFace: "Center one face in the camera."
        case .multipleFaces: "Only one face, please."
        case .cameraUnavailable: "Camera unavailable."
        case .permissionDenied: "Allow camera access in System Settings."
        case .manualAuthenticationRequired: "Please authenticate manually."
        case .nativelyAuthenticated: "Native authentication completed."
        }
    }

    public var isActive: Bool {
        switch self {
        case .initializing, .scanning, .assessing, .poorLighting, .noFace, .multipleFaces: true
        default: false
        }
    }
}
