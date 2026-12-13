import Foundation
import NotchakoExtensionKit
import NotchWhoContract

/// Why NotchWho was started, or asked for something while running
/// (architecture section 9).
public enum NotchWhoLaunchRequest: Equatable, Sendable {
    /// Notchako started it: no window, no Dock icon.
    case background
    /// Someone asked for the settings window.
    case settings
    /// A plain launch from Finder or the Dock, or a reopen while running: show the window.
    case user

    public static let backgroundArgument = "--background"
    public static let settingsArgument = "--settings"
    public static var urlScheme: String { NotchWhoExtension.descriptor.urlScheme }

    /// Reads the command line. Anything else, including no argument, is a plain launch.
    public init(arguments: [String]) {
        let flags = arguments.dropFirst()
        if flags.contains(Self.settingsArgument) {
            self = .settings
        } else if flags.contains(Self.backgroundArgument) {
            self = .background
        } else {
            self = .user
        }
    }

    /// `notchako-notchwho://background` or `notchako-notchwho://settings`.
    /// Any other URL is not for NotchWho and returns nil.
    public init?(url: URL) {
        guard url.scheme?.lowercased() == Self.urlScheme else { return nil }
        switch url.host?.lowercased() {
        case NotchakoHost.backgroundLaunchHost: self = .background
        case NotchakoHost.settingsLaunchHost: self = .settings
        default: return nil
        }
    }

    /// Whether this request shows the window.
    public var showsWindow: Bool { self != .background }
}
