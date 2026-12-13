import Foundation

/// `manifest.json`, shipped inside each companion at
/// `Contents/Resources/manifest.json`.
///
/// The manifest is descriptive metadata only. It is never proof of who built
/// the companion or of what it is allowed to do: identity comes from the code
/// signature, and the allowed capabilities come from the host's own
/// `ExtensionDescriptor`.
public struct ExtensionManifest: Codable, Equatable, Sendable {
    public var id: ExtensionIdentifier
    public var name: String
    public var version: ExtensionVersion
    /// Version of the NotchakoExtensionKit contract the companion was built for.
    public var apiVersion: Int
    public var publisher: String
    public var executionMode: ExtensionExecutionMode
    public var capabilities: [ExtensionCapability]
    public var permissions: [ExtensionPermission]
    public var experimental: Bool
    /// One line for the Extensions page (optional).
    public var summary: String?
    /// Oldest Notchako this companion works with (optional).
    public var minimumHostVersion: ExtensionVersion?

    public static let fileName = "manifest.json"
    public static let maximumFileBytes = 16 * 1024
    /// The contract version this copy of the kit implements.
    public static let currentAPIVersion = 1

    public init(id: ExtensionIdentifier, name: String, version: ExtensionVersion,
                apiVersion: Int = ExtensionManifest.currentAPIVersion, publisher: String,
                executionMode: ExtensionExecutionMode = .onDemand,
                capabilities: [ExtensionCapability], permissions: [ExtensionPermission],
                experimental: Bool = false, summary: String? = nil,
                minimumHostVersion: ExtensionVersion? = nil) {
        self.id = id
        self.name = name
        self.version = version
        self.apiVersion = apiVersion
        self.publisher = publisher
        self.executionMode = executionMode
        self.capabilities = capabilities
        self.permissions = permissions
        self.experimental = experimental
        self.summary = summary
        self.minimumHostVersion = minimumHostVersion
    }

    /// Parses and validates manifest bytes. Unknown keys are ignored so newer
    /// companions keep working; every known key is checked strictly.
    public static func decode(_ data: Data) throws -> ExtensionManifest {
        guard data.count <= maximumFileBytes else {
            throw ExtensionError.invalidManifest("The manifest is larger than \(maximumFileBytes) bytes.")
        }
        let manifest: ExtensionManifest
        do {
            manifest = try JSONDecoder().decode(ExtensionManifest.self, from: data)
        } catch {
            throw ExtensionError.invalidManifest("The manifest is not valid JSON for this format.")
        }
        try manifest.validate()
        return manifest
    }

    public func validate() throws {
        func invalid(_ reason: String) -> ExtensionError { .invalidManifest(reason) }
        guard id.isWellFormed else { throw invalid("id must be a reverse-DNS identifier.") }
        guard ExtensionText.isDisplayText(name, max: 64) else { throw invalid("name must be 1 to 64 printable characters.") }
        guard ExtensionText.isDisplayText(publisher, max: 64) else { throw invalid("publisher must be 1 to 64 printable characters.") }
        guard (1...1_000).contains(apiVersion) else { throw invalid("apiVersion is out of range.") }
        guard capabilities.count <= 16, Set(capabilities).count == capabilities.count,
              capabilities.allSatisfy(\.isWellFormed) else { throw invalid("capabilities must be up to 16 unique tokens.") }
        guard permissions.count <= 16, Set(permissions).count == permissions.count,
              permissions.allSatisfy(\.isWellFormed) else { throw invalid("permissions must be up to 16 unique tokens.") }
        if let summary, !ExtensionText.isDisplayText(summary, max: 200) {
            throw invalid("summary must be 1 to 200 printable characters.")
        }
    }
}

/// What the host itself knows about an extension it is willing to talk to: the
/// allow-list entry. Compiled into the host (and into the companion, for its
/// own entry), never read from disk or from the wire.
public struct ExtensionDescriptor: Identifiable, Hashable, Sendable {
    public let id: ExtensionIdentifier
    /// The only bundle identifier accepted as this extension's companion.
    public let bundleIdentifier: String
    public let displayName: String
    public let summary: String
    /// File name of the companion's listening socket inside the shared IPC directory.
    public let socketName: String
    /// URL scheme the companion registers, used to start it in the background
    /// (`<scheme>://background`) or to show its window (`<scheme>://settings`).
    public let urlScheme: String
    /// Capabilities the host accepts from this extension. Anything else it claims is ignored.
    public let capabilities: Set<ExtensionCapability>
    public let permissions: Set<ExtensionPermission>
    public let supportedAPIVersions: ClosedRange<Int>
    /// Companions older than this must be updated before they are used.
    public let minimumVersion: ExtensionVersion
    public let isExperimental: Bool
    /// SF Symbol shown when the companion's own icon is unavailable.
    public let symbolName: String

    public init(id: ExtensionIdentifier, bundleIdentifier: String, displayName: String, summary: String,
                socketName: String, urlScheme: String, capabilities: Set<ExtensionCapability>,
                permissions: Set<ExtensionPermission>, supportedAPIVersions: ClosedRange<Int>,
                minimumVersion: ExtensionVersion, isExperimental: Bool, symbolName: String) {
        self.id = id
        self.bundleIdentifier = bundleIdentifier
        self.displayName = displayName
        self.summary = summary
        self.socketName = socketName
        self.urlScheme = urlScheme
        self.capabilities = capabilities
        self.permissions = permissions
        self.supportedAPIVersions = supportedAPIVersions
        self.minimumVersion = minimumVersion
        self.isExperimental = isExperimental
        self.symbolName = symbolName
    }

    public static let maximumSocketNameBytes = 12

    /// Catches a mistyped allow-list entry in tests.
    public var isWellFormed: Bool {
        id.isWellFormed
            && ExtensionIdentifier(bundleIdentifier).isWellFormed
            && ExtensionText.isDisplayText(displayName, max: 64)
            && ExtensionText.isDisplayText(summary, max: 200)
            && (1...Self.maximumSocketNameBytes).contains(socketName.utf8.count)
            && socketName.utf8.allSatisfy { ($0 >= 0x61 && $0 <= 0x7A) || ($0 >= 0x30 && $0 <= 0x39) }
            && ExtensionText.isToken(urlScheme, max: 32) && !urlScheme.contains("_")
            && supportedAPIVersions.lowerBound >= 1
    }
}

/// Whether an installed companion and this host can work together.
public enum ExtensionCompatibility: Equatable, Sendable {
    public enum Reason: Equatable, Sendable {
        case identifierMismatch
        case extensionVersionBelowMinimum(ExtensionVersion)
        case apiVersionTooOld(Int)
        case apiVersionTooNew(Int)
        case hostVersionBelowMinimum(ExtensionVersion)
    }

    case compatible
    /// The companion has to be updated.
    case updateRequired(Reason)
    /// Notchako has to be updated, or the pair cannot work at all.
    case incompatible(Reason)

    public var isCompatible: Bool { self == .compatible }

    public static func evaluate(manifest: ExtensionManifest, descriptor: ExtensionDescriptor,
                                hostVersion: ExtensionVersion) -> ExtensionCompatibility {
        guard manifest.id == descriptor.id else { return .incompatible(.identifierMismatch) }
        if manifest.apiVersion < descriptor.supportedAPIVersions.lowerBound {
            return .updateRequired(.apiVersionTooOld(manifest.apiVersion))
        }
        if manifest.apiVersion > descriptor.supportedAPIVersions.upperBound {
            return .incompatible(.apiVersionTooNew(manifest.apiVersion))
        }
        if manifest.version < descriptor.minimumVersion {
            return .updateRequired(.extensionVersionBelowMinimum(descriptor.minimumVersion))
        }
        if let minimumHost = manifest.minimumHostVersion, hostVersion < minimumHost {
            return .incompatible(.hostVersionBelowMinimum(minimumHost))
        }
        return .compatible
    }
}
