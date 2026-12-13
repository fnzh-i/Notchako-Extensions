import Foundation

/// Stable identity of one extension. By convention it equals the companion
/// app's bundle identifier.
public struct ExtensionIdentifier: RawRepresentable, Hashable, Codable, Sendable,
                                   ExpressibleByStringLiteral, CustomStringConvertible {
    public let rawValue: String

    public init(rawValue: String) { self.rawValue = rawValue }
    public init(_ rawValue: String) { self.rawValue = rawValue }
    public init(stringLiteral value: String) { self.rawValue = value }

    public var description: String { rawValue }

    /// Reverse-DNS: 3…128 bytes of ASCII letters, digits, "-" or ".", with at
    /// least two non-empty labels.
    public var isWellFormed: Bool {
        guard (3...128).contains(rawValue.utf8.count) else { return false }
        let labels = rawValue.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 2 else { return false }
        return labels.allSatisfy { label in
            !label.isEmpty && label.utf8.allSatisfy { ExtensionText.isAlphanumeric($0) || $0 == 0x2D }
        }
    }
}

/// A plain "major.minor.patch" version.
public struct ExtensionVersion: Hashable, Comparable, Codable, Sendable,
                                CustomStringConvertible, LosslessStringConvertible {
    public let major: Int
    public let minor: Int
    public let patch: Int

    public init(_ major: Int, _ minor: Int = 0, _ patch: Int = 0) {
        self.major = max(0, major)
        self.minor = max(0, minor)
        self.patch = max(0, patch)
    }

    /// "1", "1.2" or "1.2.3": one to three decimal components of at most six
    /// digits each. Anything else (suffixes, spaces, signs) is rejected.
    public init?(_ description: String) {
        let parts = description.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...3).contains(parts.count) else { return nil }
        var numbers: [Int] = []
        for part in parts {
            guard (1...6).contains(part.utf8.count),
                  part.utf8.allSatisfy({ $0 >= 0x30 && $0 <= 0x39 }),
                  let value = Int(part) else { return nil }
            numbers.append(value)
        }
        while numbers.count < 3 { numbers.append(0) }
        self.init(numbers[0], numbers[1], numbers[2])
    }

    public var description: String { "\(major).\(minor).\(patch)" }

    public static func < (a: ExtensionVersion, b: ExtensionVersion) -> Bool {
        (a.major, a.minor, a.patch) < (b.major, b.minor, b.patch)
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let text = try container.decode(String.self)
        guard let value = ExtensionVersion(text) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Not a version.")
        }
        self = value
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(description)
    }
}

/// Character rules shared by identifiers, tokens and display text.
enum ExtensionText {
    static func isAlphanumeric(_ byte: UInt8) -> Bool {
        (byte >= 0x30 && byte <= 0x39) || (byte >= 0x41 && byte <= 0x5A) || (byte >= 0x61 && byte <= 0x7A)
    }

    /// 1…`max` bytes of ASCII letters, digits, ".", "-" or "_".
    static func isToken(_ text: String, max: Int = 64) -> Bool {
        (1...max).contains(text.utf8.count)
            && text.utf8.allSatisfy { isAlphanumeric($0) || $0 == 0x2E || $0 == 0x2D || $0 == 0x5F }
    }

    /// Human-readable text: not blank, at most `max` characters, no control characters.
    static func isDisplayText(_ text: String, max: Int) -> Bool {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, text.count <= max else { return false }
        return !text.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
    }

    /// Same as `isDisplayText`, but empty text is allowed.
    static func isOptionalDisplayText(_ text: String, max: Int) -> Bool {
        text.isEmpty || (text.count <= max && !text.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) })
    }
}
