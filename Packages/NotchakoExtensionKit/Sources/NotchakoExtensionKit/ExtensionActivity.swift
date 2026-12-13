import Foundation

/// One of the presentations the host already knows how to draw. A companion can
/// only pick from these; it never sends views, images of UI, or code.
public struct ExtensionActivityKind: RawRepresentable, Hashable, Codable, Sendable,
                                     ExpressibleByStringLiteral, CustomStringConvertible {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public init(stringLiteral value: String) { self.rawValue = value }
    public var description: String { rawValue }
    public var isWellFormed: Bool { ExtensionText.isToken(rawValue) }

    /// The NotchWho mascot below the notch.
    public static let recognition: ExtensionActivityKind = "recognition"
    /// Live music bars beside the notch.
    public static let visualization: ExtensionActivityKind = "visualization"
}

public enum ExtensionActivityPriority: Int, Codable, Sendable, Comparable, CaseIterable {
    /// Background decoration that anything else may cover (music bars).
    case ambient = 0
    case standard = 1
    /// Short, user-initiated moments that interrupt ambient activity (recognition).
    case urgent = 2

    public static func < (a: ExtensionActivityPriority, b: ExtensionActivityPriority) -> Bool {
        a.rawValue < b.rawValue
    }
}

/// A companion asking the host to present, or keep presenting, one activity.
/// Sending it again with the same `id` renews it.
public struct ExtensionActivityRequest: ExtensionPayload, Equatable, Identifiable {
    public static let topic = "kit.activity.begin"
    /// Longest time an activity may ask for between renewals.
    public static let maximumTimeToLive: TimeInterval = 120

    public var id: UUID
    public var kind: ExtensionActivityKind
    public var priority: ExtensionActivityPriority
    /// Seconds the activity may stay without being renewed. `nil` means "until I
    /// end it or disconnect"; the host may still cap it.
    public var timeToLive: TimeInterval?

    public init(id: UUID = UUID(), kind: ExtensionActivityKind, priority: ExtensionActivityPriority,
                timeToLive: TimeInterval? = nil) {
        self.id = id
        self.kind = kind
        self.priority = priority
        self.timeToLive = timeToLive
    }

    public func validate() throws {
        guard kind.isWellFormed else { throw ExtensionError.schema(topic: Self.topic, reason: "kind is not a token.") }
        if let timeToLive, !(timeToLive > 0 && timeToLive <= Self.maximumTimeToLive) {
            throw ExtensionError.schema(topic: Self.topic, reason: "timeToLive is out of range.")
        }
    }
}

/// A companion ending one of its own activities.
public struct ExtensionActivityEnd: ExtensionPayload, Equatable {
    public static let topic = "kit.activity.end"
    public var id: UUID
    public init(id: UUID) { self.id = id }
}

/// An activity the host accepted. `owner` is taken from the authenticated
/// connection the request arrived on, never from the message itself.
public struct ExtensionActivity: Equatable, Sendable, Identifiable {
    public let id: UUID
    public let owner: ExtensionIdentifier
    public let kind: ExtensionActivityKind
    public let priority: ExtensionActivityPriority
    /// Seconds on the host's monotonic clock.
    public let startedAt: TimeInterval
    /// Seconds on the host's monotonic clock; `nil` = no expiry.
    public var expiresAt: TimeInterval?

    public init(id: UUID, owner: ExtensionIdentifier, kind: ExtensionActivityKind,
                priority: ExtensionActivityPriority, startedAt: TimeInterval, expiresAt: TimeInterval?) {
        self.id = id
        self.owner = owner
        self.kind = kind
        self.priority = priority
        self.startedAt = startedAt
        self.expiresAt = expiresAt
    }

    public func isExpired(at now: TimeInterval) -> Bool {
        if let expiresAt { return now >= expiresAt }
        return false
    }
}
