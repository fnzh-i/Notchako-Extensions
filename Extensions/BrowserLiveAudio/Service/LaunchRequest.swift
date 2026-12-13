import BrowserLiveAudioContract
import Foundation
import NotchakoExtensionKit

/// Why the app was started, or asked to do something while it runs
/// (architecture section 9: two ways to start).
public enum LaunchRequest: Equatable, Sendable {
    /// Notchako started it: no window, no Dock icon.
    case background
    /// Show the settings window.
    case settings

    public static let scheme = BrowserLiveAudioExtension.descriptor.urlScheme

    /// `notchako-liveaudio://background` or `notchako-liveaudio://settings`.
    /// Anything else is ignored.
    public init?(url: URL) {
        guard url.scheme?.lowercased() == Self.scheme else { return nil }
        switch url.host?.lowercased() {
        case NotchakoHost.backgroundLaunchHost: self = .background
        case NotchakoHost.settingsLaunchHost: self = .settings
        default: return nil
        }
    }

    /// `--background` or `--settings` on the command line. The last one wins.
    public init?(arguments: [String]) {
        var found: LaunchRequest?
        for argument in arguments.dropFirst() {
            switch argument {
            case "--background": found = .background
            case "--settings": found = .settings
            default: continue
            }
        }
        guard let found else { return nil }
        self = found
    }
}
