import Foundation

/// Facts about the host that every companion needs to recognise it.
public enum NotchakoHost {
    /// The only bundle identifiers a companion accepts a connection from:
    /// the Mac App Store edition and the Direct edition.
    public static let bundleIdentifiers: Set<String> = ["dev.fnsh.notchako", "dev.fnsh.notchako.direct"]

    /// The shared App Group is `<Team ID>.` followed by this suffix. The Team ID
    /// is read from the running app's own code signature, never hard-coded.
    public static let applicationGroupSuffix = "dev.fnsh.notchako"

    /// Folder inside the App Group container that holds the companions' sockets.
    public static let socketDirectoryName = "ipc"

    /// Path of the URL a host opens to start a companion without showing its window.
    public static let backgroundLaunchHost = "background"
    /// Path of the URL that asks a companion to show its settings window.
    public static let settingsLaunchHost = "settings"
}
