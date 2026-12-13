import Foundation

/// The twelve states the Extensions page can show for one extension.
public enum ExtensionLifecycleState: String, Codable, Sendable, CaseIterable {
    /// No companion with the approved bundle identifier was found.
    case notInstalled
    /// Found and trusted, but the user has not turned it on yet.
    case installed
    /// The user turned it off. Nothing of it runs.
    case disabled
    /// Starting the companion or completing the handshake.
    case connecting
    /// Turned on and usable. An on-demand companion may not be running right now.
    case ready
    /// The companion is doing work (a recognition session, audio capture).
    case active
    /// Connected but paused (sleep, low power, or the host asked it to wait).
    case suspended
    /// The connection dropped unexpectedly.
    case disconnected
    /// This Notchako cannot work with the installed companion.
    case incompatible
    /// The companion needs a macOS permission before it can work.
    case permissionRequired
    /// The companion is too old and must be updated.
    case updateRequired
    /// Untrusted signature, failed launch, rejected handshake or a companion fault.
    case error
}

/// What a connected companion says about itself.
public enum ExtensionReportedState: String, Codable, Sendable, CaseIterable {
    case ready, active, suspended, permissionRequired, error
}

/// The facts the host knows about one extension. `state` is always derived from
/// them, so the page can never show a combination that does not exist.
public struct ExtensionLifecycle: Equatable, Sendable {
    public enum Installation: Equatable, Sendable {
        case missing
        case present
        /// Found, but its code signature or identity was not accepted.
        case untrusted
    }

    /// The user's own choice, stored by the host.
    public enum Preference: Equatable, Sendable { case undecided, enabled, disabled }

    public enum Link: Equatable, Sendable {
        /// Not connected, and that is expected (never started, or it quit when idle).
        case idle
        case connecting
        case connected
        /// The connection ended without a goodbye.
        case lost
    }

    public var installation: Installation
    public var compatibility: ExtensionCompatibility
    public var preference: Preference
    public var link: Link
    /// Latest report from the companion. Kept after an idle quit so "permission
    /// required" stays visible; cleared when the companion is replaced.
    public var report: ExtensionReportedState?
    /// A host-side failure (launch, handshake, timeout) that still needs attention.
    public var hasFailure: Bool

    public init(installation: Installation = .missing, compatibility: ExtensionCompatibility = .compatible,
                preference: Preference = .undecided, link: Link = .idle,
                report: ExtensionReportedState? = nil, hasFailure: Bool = false) {
        self.installation = installation
        self.compatibility = compatibility
        self.preference = preference
        self.link = link
        self.report = report
        self.hasFailure = hasFailure
    }

    public var state: ExtensionLifecycleState {
        switch installation {
        case .missing: return .notInstalled
        case .untrusted: return .error
        case .present: break
        }
        switch compatibility {
        case .updateRequired: return .updateRequired
        case .incompatible: return .incompatible
        case .compatible: break
        }
        switch preference {
        case .undecided: return .installed
        case .disabled: return .disabled
        case .enabled: break
        }
        switch link {
        case .connecting:
            return .connecting
        case .lost:
            return .disconnected
        case .connected:
            switch report {
            case nil: return .connecting
            case .ready: return .ready
            case .active: return .active
            case .suspended: return .suspended
            case .permissionRequired: return .permissionRequired
            case .error: return .error
            }
        case .idle:
            if hasFailure { return .error }
            switch report {
            case .permissionRequired: return .permissionRequired
            case .error: return .error
            case nil, .ready, .active, .suspended: return .ready
            }
        }
    }

    /// True when the host may start or talk to the companion.
    public var isUsable: Bool {
        installation == .present && compatibility.isCompatible && preference == .enabled
    }
}
