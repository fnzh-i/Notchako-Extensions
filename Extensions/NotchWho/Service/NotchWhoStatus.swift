import Foundation
import NotchakoExtensionKit
import NotchWhoContract

/// Everything the two status messages are made of. Booleans and one permission
/// state: nothing about a face, a model file or a profile's contents.
public struct NotchWhoStatusFacts: Equatable, Sendable {
    public var recognitionEnabled: Bool
    public var modelsReady: Bool
    public var hasProfile: Bool
    public var busy: Bool
    public var sessionRunning: Bool
    public var suspended: Bool
    public var camera: ExtensionPermissionStatus

    public init(recognitionEnabled: Bool, modelsReady: Bool, hasProfile: Bool, busy: Bool,
                sessionRunning: Bool, suspended: Bool, camera: ExtensionPermissionStatus) {
        self.recognitionEnabled = recognitionEnabled
        self.modelsReady = modelsReady
        self.hasProfile = hasProfile
        self.busy = busy
        self.sessionRunning = sessionRunning
        self.suspended = suspended
        self.camera = camera
    }

    /// For the NotchWho card on Notchako's Extensions page.
    public var statusEvent: NotchWhoStatusEvent {
        NotchWhoStatusEvent(recognitionEnabled: recognitionEnabled, modelsReady: modelsReady,
                            hasProfile: hasProfile, busy: busy)
    }

    /// The camera was refused, so nothing can work until the user changes that in System Settings.
    public var cameraRefused: Bool { camera == .denied || camera == .restricted }

    /// The kit's status report. The permissions field always carries the real camera status.
    public var report: ExtensionStatusReport {
        let permissions: [ExtensionPermission: ExtensionPermissionStatus] = [.camera: camera]
        if sessionRunning {
            return ExtensionStatusReport(state: .active, permissions: permissions, detail: "session",
                                         message: String(localized: "A face check is running."))
        }
        if suspended {
            return ExtensionStatusReport(state: .suspended, permissions: permissions, detail: "suspended",
                                         message: String(localized: "Paused by Notchako."))
        }
        if recognitionEnabled, cameraRefused {
            return ExtensionStatusReport(state: .permissionRequired, permissions: permissions,
                                         detail: camera == .restricted ? "cameraRestricted" : "cameraDenied",
                                         message: String(localized: "Allow camera access for NotchWho in System Settings."))
        }
        if !recognitionEnabled {
            return ExtensionStatusReport(state: .ready, permissions: permissions, detail: "recognitionOff",
                                         message: String(localized: "Recognition is off. Turn it on in NotchWho."))
        }
        if !modelsReady {
            return ExtensionStatusReport(state: .ready, permissions: permissions, detail: "modelsUnavailable",
                                         message: String(localized: "No validated face models are installed."))
        }
        if !hasProfile {
            return ExtensionStatusReport(state: .ready, permissions: permissions, detail: "noProfile",
                                         message: String(localized: "Set up a facial profile in NotchWho."))
        }
        return ExtensionStatusReport(state: .ready, permissions: permissions)
    }
}
