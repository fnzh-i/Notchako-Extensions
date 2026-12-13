import Foundation

/// A typed message body. `topic` says which type it is; the body travels as JSON.
///
/// Every message type is declared up front in this package or in one of the
/// contract modules. There is no generic "run this" message.
public protocol ExtensionPayload: Codable, Sendable {
    /// ASCII letters, digits, ".", "-" or "_", at most `ExtensionWire.maximumTopicBytes` bytes.
    static var topic: String { get }
    /// Checks that decoding alone cannot express (ranges, lengths, counts).
    func validate() throws
}

extension ExtensionPayload {
    public func validate() throws {}
}

/// One JSON configuration for both ends.
public enum ExtensionJSON {
    public static func encode<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        encoder.outputFormatting = [.withoutEscapingSlashes]
        return try encoder.encode(value)
    }

    public static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return try decoder.decode(type, from: data)
    }

    fileprivate static func pack<P: ExtensionPayload>(_ payload: P) throws -> Data {
        try payload.validate()
        do {
            return try encode(payload)
        } catch {
            throw ExtensionError.schema(topic: P.topic, reason: "The message could not be encoded.")
        }
    }

    fileprivate static func unpack<P: ExtensionPayload>(_ type: P.Type, topic: String, data: Data) throws -> P {
        guard topic == P.topic else {
            throw ExtensionError.schema(topic: topic, reason: "Expected a \"\(P.topic)\" message.")
        }
        let payload: P
        do {
            payload = try decode(type, from: data)
        } catch {
            // The decoding error can quote message content, so it is not passed on.
            throw ExtensionError.schema(topic: topic, reason: "The message body does not match its format.")
        }
        try payload.validate()
        return payload
    }
}

/// Host → companion.
public struct ExtensionCommand: Equatable, Sendable {
    public var topic: String
    /// JSON body; may be empty.
    public var payload: Data

    public init(topic: String, payload: Data = Data()) {
        self.topic = topic
        self.payload = payload
    }

    /// Validates and encodes a typed command.
    public init<P: ExtensionPayload>(_ payload: P) throws {
        self.init(topic: P.topic, payload: try ExtensionJSON.pack(payload))
    }

    public func carries<P: ExtensionPayload>(_ type: P.Type) -> Bool { topic == P.topic }

    /// Decodes and validates the body. Throws `ExtensionError.schema` when it does not fit.
    public func decode<P: ExtensionPayload>(_ type: P.Type) throws -> P {
        try ExtensionJSON.unpack(type, topic: topic, data: payload)
    }
}

/// Companion → host.
public struct ExtensionEvent: Equatable, Sendable {
    public var topic: String
    /// JSON body; may be empty.
    public var payload: Data

    public init(topic: String, payload: Data = Data()) {
        self.topic = topic
        self.payload = payload
    }

    /// Validates and encodes a typed event.
    public init<P: ExtensionPayload>(_ payload: P) throws {
        self.init(topic: P.topic, payload: try ExtensionJSON.pack(payload))
    }

    public func carries<P: ExtensionPayload>(_ type: P.Type) -> Bool { topic == P.topic }

    /// Decodes and validates the body. Throws `ExtensionError.schema` when it does not fit.
    public func decode<P: ExtensionPayload>(_ type: P.Type) throws -> P {
        try ExtensionJSON.unpack(type, topic: topic, data: payload)
    }
}

// MARK: - Handshake

/// First frame on every connection (host → companion). The fields are
/// informational: the companion decides whom to trust from the connection's
/// code signature, not from what this message claims.
public struct ExtensionHello: ExtensionPayload, Equatable {
    public static let topic = "kit.hello"

    public var hostBundleIdentifier: String
    public var hostVersion: ExtensionVersion
    public var minimumWireVersion: Int
    public var maximumWireVersion: Int
    public var minimumAPIVersion: Int
    public var maximumAPIVersion: Int

    public init(hostBundleIdentifier: String, hostVersion: ExtensionVersion,
                wireVersions: ClosedRange<Int> = ExtensionWire.supportedVersions,
                apiVersions: ClosedRange<Int>) {
        self.hostBundleIdentifier = hostBundleIdentifier
        self.hostVersion = hostVersion
        minimumWireVersion = wireVersions.lowerBound
        maximumWireVersion = wireVersions.upperBound
        minimumAPIVersion = apiVersions.lowerBound
        maximumAPIVersion = apiVersions.upperBound
    }

    public var wireVersions: ClosedRange<Int> { minimumWireVersion...max(minimumWireVersion, maximumWireVersion) }
    public var apiVersions: ClosedRange<Int> { minimumAPIVersion...max(minimumAPIVersion, maximumAPIVersion) }

    public func validate() throws {
        guard ExtensionIdentifier(hostBundleIdentifier).isWellFormed else {
            throw ExtensionError.schema(topic: Self.topic, reason: "hostBundleIdentifier is not an identifier.")
        }
        guard minimumWireVersion >= 1, maximumWireVersion >= minimumWireVersion, maximumWireVersion <= 255,
              minimumAPIVersion >= 1, maximumAPIVersion >= minimumAPIVersion, maximumAPIVersion <= 1_000 else {
            throw ExtensionError.schema(topic: Self.topic, reason: "A version range is not valid.")
        }
    }
}

/// The companion's answer to a hello it accepts. `session` is a fresh random
/// identifier; every later frame in both directions must carry it.
public struct ExtensionWelcome: ExtensionPayload, Equatable {
    public static let topic = "kit.welcome"

    public var session: UUID
    public var wireVersion: Int
    public var manifest: ExtensionManifest
    public var status: ExtensionStatusReport

    public init(session: UUID, wireVersion: Int, manifest: ExtensionManifest, status: ExtensionStatusReport) {
        self.session = session
        self.wireVersion = wireVersion
        self.manifest = manifest
        self.status = status
    }

    public func validate() throws {
        guard session != ExtensionFrame.noSession else {
            throw ExtensionError.schema(topic: Self.topic, reason: "session must not be empty.")
        }
        guard (1...255).contains(wireVersion) else {
            throw ExtensionError.schema(topic: Self.topic, reason: "wireVersion is out of range.")
        }
        do { try manifest.validate() } catch {
            throw ExtensionError.schema(topic: Self.topic, reason: "The manifest is not valid.")
        }
        try status.validate()
    }
}

/// Either side refusing the handshake. The sender closes the connection right after.
public struct ExtensionRejection: ExtensionPayload, Equatable {
    public static let topic = "kit.reject"

    public var code: ExtensionError.RejectionCode
    public var message: String

    public init(code: ExtensionError.RejectionCode, message: String) {
        self.code = code
        self.message = message
    }

    public func validate() throws {
        guard ExtensionText.isOptionalDisplayText(message, max: 200) else {
            throw ExtensionError.schema(topic: Self.topic, reason: "message is too long.")
        }
    }
}

// MARK: - Status

/// A companion describing itself. Sent in the welcome and whenever something changes.
public struct ExtensionStatusReport: ExtensionPayload, Equatable {
    public static let topic = "kit.status"

    public var state: ExtensionReportedState
    /// Keyed by `ExtensionPermission.rawValue`.
    public var permissions: [String: ExtensionPermissionStatus]
    /// Short machine-readable reason, for example "modelsUnavailable".
    public var detail: String?
    /// One short line a person can read.
    public var message: String?

    public init(state: ExtensionReportedState,
                permissions: [ExtensionPermission: ExtensionPermissionStatus] = [:],
                detail: String? = nil, message: String? = nil) {
        self.state = state
        self.permissions = Dictionary(uniqueKeysWithValues: permissions.map { ($0.key.rawValue, $0.value) })
        self.detail = detail
        self.message = message
    }

    public func status(of permission: ExtensionPermission) -> ExtensionPermissionStatus? {
        permissions[permission.rawValue]
    }

    public func validate() throws {
        guard permissions.count <= 16, permissions.keys.allSatisfy({ ExtensionText.isToken($0) }) else {
            throw ExtensionError.schema(topic: Self.topic, reason: "permissions is not valid.")
        }
        if let detail, !ExtensionText.isToken(detail) {
            throw ExtensionError.schema(topic: Self.topic, reason: "detail is not a token.")
        }
        if let message, !ExtensionText.isOptionalDisplayText(message, max: 200) {
            throw ExtensionError.schema(topic: Self.topic, reason: "message is too long.")
        }
    }
}

/// A polite goodbye. A connection that ends without one counts as lost.
public struct ExtensionGoodbye: ExtensionPayload, Equatable {
    public static let topic = "kit.goodbye"

    /// Unknown values decode as `.other`.
    public enum Reason: String, Codable, Sendable, CaseIterable {
        /// The companion has nothing to do and is quitting to save resources.
        case idle
        /// The user turned the extension off.
        case disabled
        /// The companion was asked to shut down.
        case shutdown
        /// Notchako is quitting.
        case hostQuit
        /// A newer copy of the same app is taking over.
        case replaced
        case error
        case other

        public init(from decoder: Decoder) throws {
            let text = try decoder.singleValueContainer().decode(String.self)
            self = Reason(rawValue: text) ?? .other
        }
    }

    public var reason: Reason
    public init(reason: Reason) { self.reason = reason }
}

// MARK: - Standard commands

/// Lifecycle requests every companion understands.
public struct ExtensionLifecycleCommand: ExtensionPayload, Equatable {
    public static let topic = "kit.lifecycle"

    public enum Action: String, Codable, Sendable, CaseIterable {
        /// Pause all work and release the camera, audio taps and timers.
        case suspend
        case resume
        /// Stop everything and quit.
        case shutdown
        /// Show the companion's own settings window.
        case openSettings
        /// Send a fresh `ExtensionStatusReport`.
        case reportStatus
        /// The user asked for a macOS permission prompt. Only ever sent after a click.
        case requestPermission
    }

    public var action: Action
    /// Required for `requestPermission`.
    public var permission: ExtensionPermission?

    public init(action: Action, permission: ExtensionPermission? = nil) {
        self.action = action
        self.permission = permission
    }

    public func validate() throws {
        if action == .requestPermission {
            guard let permission, permission.isWellFormed else {
                throw ExtensionError.schema(topic: Self.topic, reason: "requestPermission needs a permission.")
            }
        }
    }
}
