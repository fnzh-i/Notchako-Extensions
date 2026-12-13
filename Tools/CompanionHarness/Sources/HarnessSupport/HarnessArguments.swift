import Foundation

/// A usage mistake. The harness prints it and exits with `HarnessExit.usage`.
public struct HarnessUsageError: Error, Equatable, CustomStringConvertible {
    public var description: String
    public init(_ description: String) { self.description = description }
}

/// The command line, split into flags with values, plain switches and a
/// launch URL. Only the flags a harness names are accepted, so a typo fails
/// loudly instead of being ignored.
public struct HarnessArguments: Equatable, Sendable {
    public private(set) var values: [String: [String]] = [:]
    public private(set) var switches: Set<String> = []
    /// `<scheme>://background` or `<scheme>://settings`, as Launch Services would pass them.
    public private(set) var urls: [URL] = []

    public init(_ arguments: [String], valueFlags: Set<String>, switchFlags: Set<String>) throws {
        var rest = arguments[...]
        while let argument = rest.popFirst() {
            if valueFlags.contains(argument) {
                guard let value = rest.popFirst() else { throw HarnessUsageError("\(argument) needs a value.") }
                values[argument, default: []].append(value)
            } else if switchFlags.contains(argument) {
                switches.insert(argument)
            } else if !argument.hasPrefix("-"), let url = URL(string: argument), url.scheme != nil {
                urls.append(url)
            } else {
                throw HarnessUsageError("Unknown argument \(argument).")
            }
        }
    }

    /// The last value given for `flag`.
    public func value(_ flag: String) -> String? { values[flag]?.last }

    /// Every value given for a repeatable flag.
    public func all(_ flag: String) -> [String] { values[flag] ?? [] }

    public func has(_ flag: String) -> Bool { switches.contains(flag) }

    /// A number of seconds within `range`, or `fallback` when the flag is absent.
    public func seconds(_ flag: String, default fallback: TimeInterval,
                        range: ClosedRange<TimeInterval> = 0...3_600) throws -> TimeInterval {
        guard let text = value(flag) else { return fallback }
        guard let seconds = TimeInterval(text), seconds.isFinite, range.contains(seconds) else {
            throw HarnessUsageError("\(flag) takes a number of seconds from \(range.lowerBound) to \(range.upperBound).")
        }
        return seconds
    }
}

/// How the harness was started, the same two ways a companion app can be.
public enum HarnessLaunchMode: String, Equatable, Sendable {
    /// Started by Notchako (`--background` or `<scheme>://background`).
    case background
    /// Asked for its settings (`--settings` or `<scheme>://settings`). The
    /// harness has no window; it only notes the request.
    case settings
    /// Started by hand with neither.
    case user
}

/// What both harnesses take on the command line and from the environment.
public struct HarnessCommonOptions: Equatable, Sendable {
    /// Flags every harness accepts.
    public static let valueFlags: Set<String> = ["--manifest", "--idle-delay", "--allow-host"]
    public static let switchFlags: Set<String> = ["--background", "--settings"]
    /// The socket folder. Required, so a harness never touches the shared
    /// development folder a real debug companion would use.
    public static let socketDirectoryVariable = "NOTCHAKO_EXTENSION_IPC_DIR"

    public var launchMode: HarnessLaunchMode
    /// A manifest file; `nil` reads `Contents/Resources/manifest.json` of the bundle around the executable.
    public var manifest: URL?
    /// Seconds without a host, window or session before quitting (architecture section 9).
    public var idleDelay: TimeInterval
    /// Signing identifiers accepted as Notchako besides its own (for example a test runner).
    public var allowedHosts: Set<String>
    public var socketDirectory: URL

    public init(_ arguments: HarnessArguments, environment: [String: String], scheme: String,
                defaultIdleDelay: TimeInterval) throws {
        var mode = HarnessLaunchMode.user
        for url in arguments.urls {
            guard url.scheme == scheme else { throw HarnessUsageError("Unknown URL \(url.absoluteString).") }
            switch url.host {
            case "background": mode = .background
            case "settings": mode = .settings
            default: throw HarnessUsageError("Unknown URL \(url.absoluteString).")
            }
        }
        if arguments.has("--background") { mode = .background }
        if arguments.has("--settings") { mode = .settings }
        launchMode = mode
        manifest = arguments.value("--manifest").map { URL(fileURLWithPath: $0) }
        idleDelay = try arguments.seconds("--idle-delay", default: defaultIdleDelay, range: 0.1...3_600)
        allowedHosts = Set(arguments.all("--allow-host"))
        guard let folder = environment[Self.socketDirectoryVariable], !folder.isEmpty else {
            throw HarnessUsageError("Set \(Self.socketDirectoryVariable) to a private socket folder.")
        }
        socketDirectory = URL(fileURLWithPath: folder, isDirectory: true)
    }
}
