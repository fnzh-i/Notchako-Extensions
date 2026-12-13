import Foundation

/// The companion's own settings: the user's consent to listen, the capture
/// indicator, and what macOS last said about system audio recording.
public struct CompanionSettings {
    enum Key {
        static let captureConsent = "audioCaptureConsent"
        static let showsCaptureIndicator = "showsCaptureIndicator"
        static let systemPermission = "systemAudioPermission"
    }

    /// What is known about macOS's own permission. macOS offers no way to ask
    /// before the tap starts, so this is learned from the tap itself.
    public enum SystemPermission: Equatable, Sendable {
        /// The tap has not run since consent was given, or it ran but no sound
        /// has arrived yet (macOS may refuse by delivering silence).
        case unknown
        /// Sound arrived through the tap.
        case granted
        /// macOS refused to create the tap.
        case denied
    }

    let store: PreferenceStore

    public init(store: PreferenceStore) {
        self.store = store
    }

    /// The user agreed, inside this app, that it may listen to the Mac's sound.
    public var hasCaptureConsent: Bool {
        get { store.bool(forKey: Key.captureConsent) ?? false }
        nonmutating set { store.set(newValue ? true : nil, forKey: Key.captureConsent) }
    }

    /// Show the menu bar item while capture runs. On unless the user turned it off.
    public var showsCaptureIndicator: Bool {
        get { store.bool(forKey: Key.showsCaptureIndicator) ?? true }
        nonmutating set { store.set(newValue ? nil : false, forKey: Key.showsCaptureIndicator) }
    }

    public var systemPermission: SystemPermission {
        get {
            switch store.bool(forKey: Key.systemPermission) {
            case true?: .granted
            case false?: .denied
            case nil: .unknown
            }
        }
        nonmutating set {
            switch newValue {
            case .granted: store.set(true, forKey: Key.systemPermission)
            case .denied: store.set(false, forKey: Key.systemPermission)
            case .unknown: store.set(nil, forKey: Key.systemPermission)
            }
        }
    }
}
