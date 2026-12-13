import CryptoKit
import Darwin
import Foundation
import NotchakoExtensionKit
import os

/// What the files a bundle's signature hangs on look like on disk right now,
/// read without any file-date API: the bundle lives outside this app's
/// containers, where the privacy manifest gives no reason to read dates.
///
/// - the file identity (device and inode) of the bundle folder, `Contents`,
///   `Contents/MacOS` and the main executable, and the executable's size;
/// - the identity and a SHA-256 of `Contents/Info.plist` and
///   `Contents/_CodeSignature/CodeResources`. The second lists a hash of every
///   sealed resource, so a rebuilt or re-signed app always changes it.
///
/// Replacing, rewriting or renaming any of them changes it. An edit in place
/// that keeps a file's identity and size (inside the executable, or of a
/// sealed resource) does not; the cache's time limit covers that. `nil` when
/// a file is missing, is a symbolic link, or the executable cannot be named,
/// so such a bundle is simply never cached.
struct ExtensionBundleFingerprint: Hashable, Sendable {
    struct Item: Hashable, Sendable {
        /// Device and inode, as Foundation reports them.
        var identity: Data
        var size: Int?
        var digest: Data?
    }

    /// Info.plist is read to name the executable; a real one is a few KiB.
    static let maximumInfoPlistBytes = 1 << 20
    /// CodeResources grows with the number of resources; a large app has a few MiB.
    static let maximumCodeResourcesBytes = 16 << 20

    let items: [Item]

    init?(bundleAt url: URL) {
        let bundle = url.standardizedFileURL
        let contents = bundle.appendingPathComponent("Contents", isDirectory: true)
        let macOS = contents.appendingPathComponent("MacOS", isDirectory: true)
        let infoPlist = contents.appendingPathComponent("Info.plist", isDirectory: false)
        let codeResources = contents.appendingPathComponent("_CodeSignature/CodeResources", isDirectory: false)
        // Identities first, contents after: a file swapped in between changes
        // the next fingerprint, so the bundle is checked again.
        guard let bundleItem = Self.item(bundle, kind: .folder), let contentsItem = Self.item(contents, kind: .folder),
              let macOSItem = Self.item(macOS, kind: .folder),
              var infoItem = Self.item(infoPlist, kind: .file), var resourcesItem = Self.item(codeResources, kind: .file),
              let info = Self.read(infoPlist, limit: Self.maximumInfoPlistBytes),
              let resources = Self.read(codeResources, limit: Self.maximumCodeResourcesBytes),
              let executable = Self.executableName(info),
              let executableItem = Self.item(macOS.appendingPathComponent(executable, isDirectory: false), kind: .file)
        else { return nil }
        infoItem.digest = Data(SHA256.hash(data: info))
        resourcesItem.digest = Data(SHA256.hash(data: resources))
        items = [bundleItem, contentsItem, macOSItem, executableItem, infoItem, resourcesItem]
    }

    private enum Kind { case folder, file }

    private static func item(_ url: URL, kind: Kind) -> Item? {
        var url = url
        url.removeAllCachedResourceValues()
        let keys: Set<URLResourceKey> = [.fileResourceIdentifierKey, .isSymbolicLinkKey, .isDirectoryKey,
                                         .isRegularFileKey, .fileSizeKey]
        guard let values = try? url.resourceValues(forKeys: keys), values.isSymbolicLink == false,
              let identity = values.fileResourceIdentifier as? NSData else { return nil }
        switch kind {
        case .folder:
            guard values.isDirectory == true else { return nil }
            return Item(identity: Data(identity), size: nil, digest: nil)
        case .file:
            guard values.isRegularFile == true, let size = values.fileSize else { return nil }
            return Item(identity: Data(identity), size: size, digest: nil)
        }
    }

    /// The whole file, or `nil` when it is a link, cannot be read or is over `limit`.
    private static func read(_ url: URL, limit: Int) -> Data? {
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var data = Data()
        var chunk = [UInt8](repeating: 0, count: 64 * 1024)
        while data.count <= limit {
            let count = chunk.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress!, $0.count) }
            if count < 0, errno == EINTR { continue }
            guard count >= 0 else { return nil }
            if count == 0 { return data }
            data.append(contentsOf: chunk[0..<count])
        }
        return nil
    }

    private static func executableName(_ info: Data) -> String? {
        guard let plist = try? PropertyListSerialization.propertyList(from: info, format: nil) as? [String: Any],
              let name = plist["CFBundleExecutable"] as? String,
              !name.isEmpty, name != ".", name != "..", !name.contains("/") else { return nil }
        return name
    }
}

/// Remembers which companion bundles already passed the static signature
/// check, so discovery and every connection attempt do not re-read and
/// re-hash the whole app each time.
///
/// Only a successful verdict is kept, only while the bundle's fingerprint
/// stays the same, and never longer than `maximumAge`: a change the
/// fingerprint cannot see (an edit in place of a sealed resource or of nested
/// code) is caught by the full check after that at the latest. The check of
/// the live peer on each connection is never cached. Holds at most `capacity`
/// bundles; the least recently used one goes first.
public final class ExtensionBundleVerdictCache: Sendable {
    public static let defaultCapacity = 8
    /// Ten minutes.
    public static let defaultMaximumAge: TimeInterval = 600

    private struct Entry {
        var fingerprint: ExtensionBundleFingerprint
        var allowedIdentifiers: Set<String>
        var pin: ExtensionCodePin?
        var identity: ExtensionCodeIdentity
        var storedAt: TimeInterval
    }

    private struct State {
        var entries: [String: Entry] = [:]
        /// Bundle paths, least recently used first.
        var order: [String] = []

        mutating func touch(_ path: String) {
            order.removeAll { $0 == path }
            order.append(path)
        }
    }

    public let capacity: Int
    /// How long a verdict may be reused, in seconds of `clock`.
    public let maximumAge: TimeInterval
    private let clock: any ExtensionClock
    private let state = OSAllocatedUnfairLock(initialState: State())

    public init(capacity: Int = ExtensionBundleVerdictCache.defaultCapacity,
                maximumAge: TimeInterval = ExtensionBundleVerdictCache.defaultMaximumAge,
                clock: any ExtensionClock = ExtensionSystemClock()) {
        self.capacity = max(1, capacity)
        self.maximumAge = max(0, maximumAge)
        self.clock = clock
    }

    /// Bundles remembered right now.
    public var count: Int { state.withLock { $0.entries.count } }

    /// Forgets every verdict, so the next check of each bundle is a full one.
    public func removeAll() {
        state.withLock { $0 = State() }
    }

    func identity(forBundleAt path: String, fingerprint: ExtensionBundleFingerprint,
                  allowedIdentifiers: Set<String>, pin: ExtensionCodePin?) -> ExtensionCodeIdentity? {
        let now = clock.now
        return state.withLock { state in
            guard let entry = state.entries[path] else { return nil }
            guard now - entry.storedAt < maximumAge else {
                state.entries[path] = nil
                state.order.removeAll { $0 == path }
                return nil
            }
            guard entry.fingerprint == fingerprint, entry.allowedIdentifiers == allowedIdentifiers,
                  entry.pin == pin else { return nil }
            state.touch(path)
            return entry.identity
        }
    }

    func store(_ identity: ExtensionCodeIdentity, forBundleAt path: String, fingerprint: ExtensionBundleFingerprint,
               allowedIdentifiers: Set<String>, pin: ExtensionCodePin?) {
        let now = clock.now
        state.withLock { state in
            state.entries[path] = Entry(fingerprint: fingerprint, allowedIdentifiers: allowedIdentifiers, pin: pin,
                                        identity: identity, storedAt: now)
            state.touch(path)
            while state.order.count > capacity {
                state.entries[state.order.removeFirst()] = nil
            }
        }
    }

    func remove(bundleAt path: String) {
        state.withLock { state in
            state.entries[path] = nil
            state.order.removeAll { $0 == path }
        }
    }
}
