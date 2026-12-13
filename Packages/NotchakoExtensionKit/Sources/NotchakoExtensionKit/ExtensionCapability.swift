import Foundation

/// Something an extension can do for the notch. Open-ended on purpose: a host
/// ignores capabilities it does not know instead of failing.
public struct ExtensionCapability: RawRepresentable, Hashable, Codable, Sendable,
                                   ExpressibleByStringLiteral, CustomStringConvertible {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public init(stringLiteral value: String) { self.rawValue = value }
    public var description: String { rawValue }
    public var isWellFormed: Bool { ExtensionText.isToken(rawValue) }

    // Capabilities that belong to a single companion are declared in its
    // contract target, so hosts built without that companion carry no trace of it.
    /// Live audio levels for the music bars.
    public static let audioVisualization: ExtensionCapability = "audioVisualization"
    /// What is playing in any app, including browsers, plus playback controls.
    public static let nowPlaying: ExtensionCapability = "nowPlaying"
    /// May ask the host to present one of its predefined notch activities.
    public static let notchActivity: ExtensionCapability = "notchActivity"
    /// Reports its own status for the Extensions settings page.
    public static let statusEvents: ExtensionCapability = "statusEvents"
}

/// A macOS privacy permission the companion (never the host) asks for.
public struct ExtensionPermission: RawRepresentable, Hashable, Codable, Sendable,
                                   ExpressibleByStringLiteral, CustomStringConvertible {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public init(stringLiteral value: String) { self.rawValue = value }
    public var description: String { rawValue }
    public var isWellFormed: Bool { ExtensionText.isToken(rawValue) }

    public static let camera: ExtensionPermission = "camera"
    public static let systemAudioCapture: ExtensionPermission = "systemAudioCapture"
}

/// Where a permission stands inside the companion. Values a newer companion
/// might add decode as `.unknown`.
public enum ExtensionPermissionStatus: String, Codable, Sendable, CaseIterable {
    case notDetermined, granted, denied, restricted, unknown

    public init(from decoder: Decoder) throws {
        let text = try decoder.singleValueContainer().decode(String.self)
        self = ExtensionPermissionStatus(rawValue: text) ?? .unknown
    }
}

/// How a companion runs.
public enum ExtensionExecutionMode: String, Codable, Sendable, CaseIterable {
    /// Started by the host only while it is needed; quits when idle.
    case onDemand
    /// Keeps running once started (not used by the bundled extensions).
    case persistent
}
