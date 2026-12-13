import Foundation
import NotchakoExtensionKit

// What NotchWho and Notchako say to each other.
//
// Only semantic state crosses this boundary. No message here can carry a camera
// frame, a face crop, an embedding, a similarity score, a template, a key or a
// credential, and none may ever be added.

public extension ExtensionCapability {
    /// On-device face verification (NotchWho). Lives here, not in the core
    /// kit, so a host built without NotchWho never contains it.
    static let facialRecognition: ExtensionCapability = "facialRecognition"
}

/// NotchWho's entry in the host's allow-list. Shared so both sides agree on it.
public enum NotchWhoExtension {
    public static let identifier: ExtensionIdentifier = "dev.fnsh.notchwho"

    public static let descriptor = ExtensionDescriptor(
        id: identifier,
        bundleIdentifier: "dev.fnsh.notchwho",
        displayName: "NotchWho",
        summary: "An experimental on-device face check with a friendly notch mascot.",
        socketName: "nw",
        urlScheme: "notchako-notchwho",
        capabilities: [.facialRecognition, .notchActivity, .statusEvents],
        permissions: [.camera],
        supportedAPIVersions: 1...1,
        minimumVersion: ExtensionVersion(0, 1, 0),
        isExperimental: true,
        symbolName: "face.smiling"
    )
}

public enum LookDirection: String, Codable, CaseIterable, Sendable {
    case left, right, up, down

    public var instruction: String {
        switch self {
        // Screen-relative, which is also the user's own left/right while facing the screen.
        // The mascot's eyes point the same way.
        case .left: "Look a little to your left."
        case .right: "Look a little to your right."
        case .up: "Look up a little."
        case .down: "Look down a little."
        }
    }
}

/// Semantic recognition state. The companion reports it; Notchako decides how
/// the mascot looks for each one.
public enum NotchWhoPhase: Equatable, Sendable {
    case idle, initializing, searching, faceDetected, verifying
    case livenessChallenge(LookDirection)
    case recognized, welcome, unrecognized, retry, poorLighting, timeout
    case cameraUnavailable, authenticationFallback

    public var message: String {
        switch self {
        case .idle: ""
        case .initializing: String(localized: "Getting ready…")
        case .searching: String(localized: "Looking for you…")
        case .faceDetected: String(localized: "There you are.")
        case .verifying: String(localized: "Wait a sec…")
        case .livenessChallenge(let direction): direction.instruction
        case .recognized: String(localized: "Oh, it's you!")
        case .welcome: String(localized: "Welcome back.")
        case .unrecognized: String(localized: "Who dis?")
        case .retry: String(localized: "Let's try again.")
        case .poorLighting: String(localized: "A little more light.")
        case .timeout: String(localized: "Anyone there?")
        case .cameraUnavailable: String(localized: "Camera unavailable.")
        case .authenticationFallback: String(localized: "Authenticate manually.")
        }
    }

    /// A session is still running. Results (recognized, timeout…) are not active.
    public var isActive: Bool {
        switch self {
        case .initializing, .searching, .faceDetected, .verifying, .livenessChallenge, .poorLighting, .retry: true
        default: false
        }
    }
}

extension NotchWhoPhase: Codable {
    private enum CodingKeys: String, CodingKey { case state, look }

    private var stateName: String {
        switch self {
        case .idle: "idle"
        case .initializing: "initializing"
        case .searching: "searching"
        case .faceDetected: "faceDetected"
        case .verifying: "verifying"
        case .livenessChallenge: "livenessChallenge"
        case .recognized: "recognized"
        case .welcome: "welcome"
        case .unrecognized: "unrecognized"
        case .retry: "retry"
        case .poorLighting: "poorLighting"
        case .timeout: "timeout"
        case .cameraUnavailable: "cameraUnavailable"
        case .authenticationFallback: "authenticationFallback"
        }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        switch try container.decode(String.self, forKey: .state) {
        case "idle": self = .idle
        case "initializing": self = .initializing
        case "searching": self = .searching
        case "faceDetected": self = .faceDetected
        case "verifying": self = .verifying
        case "livenessChallenge": self = .livenessChallenge(try container.decode(LookDirection.self, forKey: .look))
        case "recognized": self = .recognized
        case "welcome": self = .welcome
        case "unrecognized": self = .unrecognized
        case "retry": self = .retry
        case "poorLighting": self = .poorLighting
        case "timeout": self = .timeout
        case "cameraUnavailable": self = .cameraUnavailable
        case "authenticationFallback": self = .authenticationFallback
        default:
            throw DecodingError.dataCorruptedError(forKey: .state, in: container, debugDescription: "Unknown phase.")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(stateName, forKey: .state)
        if case .livenessChallenge(let direction) = self { try container.encode(direction, forKey: .look) }
    }
}

// MARK: - Companion → host

/// The phase of the session shown by one activity. `.idle` ends the presentation.
public struct NotchWhoPhaseEvent: ExtensionPayload, Equatable {
    public static let topic = "notchwho.phase"

    /// The `ExtensionActivityRequest.id` this phase belongs to.
    public var activity: UUID
    public var phase: NotchWhoPhase

    public init(activity: UUID, phase: NotchWhoPhase) {
        self.activity = activity
        self.phase = phase
    }
}

/// Facts for the NotchWho card on the Extensions page. Booleans only.
public struct NotchWhoStatusEvent: ExtensionPayload, Equatable {
    public static let topic = "notchwho.status"

    /// The user turned recognition on inside NotchWho (after native authentication).
    public var recognitionEnabled: Bool
    /// Licensed, validated models with a matching calibration are installed.
    public var modelsReady: Bool
    /// An encrypted face profile exists on this Mac.
    public var hasProfile: Bool
    /// A session, setup or prompt is in progress.
    public var busy: Bool

    public init(recognitionEnabled: Bool, modelsReady: Bool, hasProfile: Bool, busy: Bool) {
        self.recognitionEnabled = recognitionEnabled
        self.modelsReady = modelsReady
        self.hasProfile = hasProfile
        self.busy = busy
    }
}

// MARK: - Host → companion

public struct NotchWhoCommand: ExtensionPayload, Equatable {
    public static let topic = "notchwho.command"

    public enum Action: String, Codable, Sendable, CaseIterable {
        /// Run one verification session now (the user pressed a button in Notchako).
        case startTest
        /// Stop whatever session is running and release the camera.
        case cancel
        /// Show NotchWho's own setup window.
        case openEnrollment
        /// Notchako's mirror is using the camera: stop and do not start sessions.
        case hostCameraBusy
        /// Notchako's mirror released the camera.
        case hostCameraFree
    }

    public var action: Action
    public init(action: Action) { self.action = action }
}
