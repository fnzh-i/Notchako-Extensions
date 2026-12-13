import Foundation
import NotchakoExtensionKit

/// Time limits and queue sizes shared by both ends of a connection.
public enum ExtensionRuntime {
    /// Longest wait for a started companion to begin listening.
    public static let launchTimeout: TimeInterval = 8
    /// Longest wait for the hello/welcome exchange once connected.
    public static let handshakeTimeout: TimeInterval = 5
    /// Outgoing messages kept per connection before the oldest replaceable one is dropped.
    public static let outgoingQueueLimit = 64
    /// Malformed messages tolerated on one connection before it is closed.
    public static let violationLimit = 3

    /// A side that has heard nothing for this long sends a ping. Long on
    /// purpose: a connected but quiet companion should cost nothing.
    public static let keepaliveInterval: TimeInterval = 15
    /// A peer that has sent nothing at all (not even a pong) for this long is lost.
    public static let keepaliveTimeout: TimeInterval = 45
    /// How long a closing side waits for its goodbye to be written.
    public static let goodbyeTimeout: TimeInterval = 1

    /// Pause between attempts to reach a companion that was just started.
    public static let connectRetryInterval: TimeInterval = 0.25
    /// First wait before reconnecting after a lost connection; doubles each time.
    public static let reconnectBaseDelay: TimeInterval = 1
    public static let reconnectMaximumDelay: TimeInterval = 30
    /// Reconnect attempts after one lost connection before giving up until asked again.
    public static let reconnectAttempts = 4

    /// Incoming messages buffered for a consumer before reading from the peer pauses.
    public static let incomingQueueLimit = 64
    /// Largest single read from a transport.
    public static let readChunkBytes = 64 * 1024
}

/// The facts a host states about itself in its hello.
public struct ExtensionHostIdentity: Equatable, Sendable {
    public var bundleIdentifier: String
    public var version: ExtensionVersion

    public init(bundleIdentifier: String, version: ExtensionVersion) {
        self.bundleIdentifier = bundleIdentifier
        self.version = version
    }
}

/// Topics this package itself defines. Contract modules add their own.
public enum ExtensionKitTopics {
    /// Events every host understands.
    public static let events: Set<String> = [
        ExtensionStatusReport.topic, ExtensionActivityRequest.topic, ExtensionActivityEnd.topic,
    ]
    /// Commands every companion understands.
    public static let commands: Set<String> = [ExtensionLifecycleCommand.topic]
}

extension ExtensionCompatibility {
    /// The verdict a handshake failure stood for: an old companion must be
    /// updated, anything else cannot work with this host.
    public init(failing reason: Reason) {
        switch reason {
        case .apiVersionTooOld, .extensionVersionBelowMinimum: self = .updateRequired(reason)
        case .identifierMismatch, .apiVersionTooNew, .hostVersionBelowMinimum: self = .incompatible(reason)
        }
    }

    /// The reason behind a verdict that is not compatible.
    public var failureReason: Reason? {
        switch self {
        case .compatible: nil
        case .updateRequired(let reason), .incompatible(let reason): reason
        }
    }
}
