import Darwin
import Foundation
import NotchakoExtensionKit

/// Finds an installed companion by bundle identifier. The host implements it
/// with `NSWorkspace.urlForApplication(withBundleIdentifier:)`; nothing is
/// scanned and only approved identifiers are ever asked for.
public protocol ExtensionLocating: Sendable {
    func applicationURL(forBundleIdentifier bundleIdentifier: String) async -> URL?
}

/// What discovery learned about one installed, trusted companion.
public struct ExtensionDiscoveryRecord: Equatable, Sendable {
    public var location: URL
    public var version: ExtensionVersion
    public var manifest: ExtensionManifest
    /// The trust verdict: the signature on disk passed the validator's policy
    /// and this is what it says. A record only exists for trusted apps.
    public var identity: ExtensionCodeIdentity
    public var compatibility: ExtensionCompatibility

    public init(location: URL, version: ExtensionVersion, manifest: ExtensionManifest,
                identity: ExtensionCodeIdentity, compatibility: ExtensionCompatibility) {
        self.location = location
        self.version = version
        self.manifest = manifest
        self.identity = identity
        self.compatibility = compatibility
    }
}

/// Locates an approved companion, checks its signature on disk, then reads
/// its manifest. The manifest is read only after the signature passed.
public struct ExtensionDiscovery: Sendable {
    public let locator: any ExtensionLocating
    public let validator: ExtensionSecurityValidator
    public let hostVersion: ExtensionVersion

    public init(locator: any ExtensionLocating, validator: ExtensionSecurityValidator, hostVersion: ExtensionVersion) {
        self.locator = locator
        self.validator = validator
        self.hostVersion = hostVersion
    }

    /// Throws `.notInstalled`, `.untrusted` or `.invalidManifest`. An app that
    /// is too old or too new is returned with its verdict in `compatibility`.
    public func discover(_ descriptor: ExtensionDescriptor) async throws -> ExtensionDiscoveryRecord {
        guard let location = await locator.applicationURL(forBundleIdentifier: descriptor.bundleIdentifier) else {
            throw ExtensionError.notInstalled
        }
        let identity = try validator.validateBundle(at: location, allowedIdentifiers: [descriptor.bundleIdentifier])
        let manifest = try Self.readManifest(inBundleAt: location)
        let compatibility = ExtensionCompatibility.evaluate(manifest: manifest, descriptor: descriptor, hostVersion: hostVersion)
        return ExtensionDiscoveryRecord(location: location, version: manifest.version, manifest: manifest,
                                        identity: identity, compatibility: compatibility)
    }

    /// Reads and validates `Contents/Resources/manifest.json`. Refuses a
    /// symbolic link at any step inside the bundle and anything over
    /// `ExtensionManifest.maximumFileBytes`; never reads more than that plus one byte.
    ///
    /// Uses no file-date API (`stat` and friends): the bundle is outside this
    /// app's containers, where the privacy manifest gives no reason to.
    public static func readManifest(inBundleAt bundle: URL) throws -> ExtensionManifest {
        let contents = bundle.appendingPathComponent("Contents", isDirectory: true)
        let resources = contents.appendingPathComponent("Resources", isDirectory: true)
        for folder in [contents, resources] {
            guard let values = resourceValues(folder, [.isSymbolicLinkKey, .isDirectoryKey]) else {
                throw ExtensionError.invalidManifest("The manifest is missing.")
            }
            guard values.isSymbolicLink == false, values.isDirectory == true else {
                throw ExtensionError.invalidManifest("The app's \(folder.lastPathComponent) folder is not a plain folder.")
            }
        }

        let file = resources.appendingPathComponent(ExtensionManifest.fileName, isDirectory: false)
        let fd = open(file.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else {
            switch errno {
            case ENOENT: throw ExtensionError.invalidManifest("The manifest is missing.")
            case ELOOP: throw ExtensionError.invalidManifest("The manifest is a symbolic link.")
            default: throw ExtensionError.invalidManifest("The manifest could not be opened.")
            }
        }
        defer { close(fd) }
        // Asked after opening: a link was already refused by O_NOFOLLOW. A pipe
        // or folder swapped in after this answer still fails the read below.
        guard resourceValues(file, [.isRegularFileKey])?.isRegularFile == true else {
            throw ExtensionError.invalidManifest("The manifest is not a plain file.")
        }

        let limit = ExtensionManifest.maximumFileBytes
        var bytes = [UInt8](repeating: 0, count: limit + 1)
        var total = 0
        while total < bytes.count {
            let count = bytes.withUnsafeMutableBytes { read(fd, $0.baseAddress! + total, $0.count - total) }
            if count < 0, errno == EINTR { continue }
            guard count >= 0 else { throw ExtensionError.invalidManifest("The manifest could not be read.") }
            if count == 0 { break }
            total += count
        }
        guard total <= limit else { throw ExtensionError.invalidManifest("The manifest is larger than \(limit) bytes.") }
        return try ExtensionManifest.decode(Data(bytes[0..<total]))
    }

    /// Fresh values for `url`, never ones Foundation cached earlier.
    private static func resourceValues(_ url: URL, _ keys: Set<URLResourceKey>) -> URLResourceValues? {
        var url = url
        url.removeAllCachedResourceValues()
        return try? url.resourceValues(forKeys: keys)
    }
}
