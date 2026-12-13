import Darwin
import Foundation
import NotchakoExtensionKit
import os

/// What the files a bundle's signature hangs on look like on disk right now:
/// device, inode, size, modification and status-change times of the bundle
/// folder, `Contents`, `Contents/Info.plist`, `Contents/MacOS`, the main
/// executable and `Contents/_CodeSignature/CodeResources`.
///
/// Replacing, rewriting, renaming or touching any of them changes it. `nil`
/// when one of them is missing or the executable cannot be named, so such a
/// bundle is simply never cached.
struct ExtensionBundleFingerprint: Hashable, Sendable {
    struct Stamp: Hashable, Sendable {
        var device: Int64
        var inode: UInt64
        var mode: UInt16
        var size: Int64
        var modified: [Int]
        var changed: [Int]

        init?(path: String) {
            var info = stat()
            guard lstat(path, &info) == 0 else { return nil }
            device = Int64(info.st_dev)
            inode = UInt64(info.st_ino)
            mode = UInt16(info.st_mode)
            size = Int64(info.st_size)
            modified = [info.st_mtimespec.tv_sec, info.st_mtimespec.tv_nsec]
            changed = [info.st_ctimespec.tv_sec, info.st_ctimespec.tv_nsec]
        }
    }

    /// Info.plist is read only to name the executable; a real one is a few KiB.
    static let maximumInfoPlistBytes = 1 << 20

    let stamps: [Stamp]

    init?(bundleAt url: URL) {
        let bundle = url.standardizedFileURL
        let contents = bundle.appendingPathComponent("Contents", isDirectory: true)
        let infoPlist = contents.appendingPathComponent("Info.plist", isDirectory: false)
        // Stamp the plist before reading it: if it changes in between, the
        // next fingerprint differs and the bundle is checked again.
        guard let bundleStamp = Stamp(path: bundle.path), let contentsStamp = Stamp(path: contents.path),
              let infoStamp = Stamp(path: infoPlist.path), infoStamp.mode & S_IFMT == S_IFREG,
              infoStamp.size <= Int64(Self.maximumInfoPlistBytes),
              let executable = Self.executableName(infoPlist: infoPlist) else { return nil }
        let macOS = contents.appendingPathComponent("MacOS", isDirectory: true)
        let paths = [macOS.path,
                     macOS.appendingPathComponent(executable, isDirectory: false).path,
                     contents.appendingPathComponent("_CodeSignature/CodeResources", isDirectory: false).path]
        var stamps = [bundleStamp, contentsStamp, infoStamp]
        for path in paths {
            guard let stamp = Stamp(path: path) else { return nil }
            stamps.append(stamp)
        }
        self.stamps = stamps
    }

    private static func executableName(infoPlist: URL) -> String? {
        guard let data = try? Data(contentsOf: infoPlist, options: .uncached),
              data.count <= maximumInfoPlistBytes,
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let name = plist["CFBundleExecutable"] as? String,
              !name.isEmpty, name != ".", name != "..", !name.contains("/") else { return nil }
        return name
    }
}

/// Remembers which companion bundles already passed the static signature
/// check, so discovery and every connection attempt do not re-read and
/// re-hash the whole app each time.
///
/// Only a successful verdict is kept, and only for as long as the bundle's
/// fingerprint stays the same; any change on disk means a full check again.
/// The check of the live peer on each connection is never cached.
/// Holds at most `capacity` bundles; the least recently used one goes first.
public final class ExtensionBundleVerdictCache: Sendable {
    public static let defaultCapacity = 8

    private struct Entry {
        var fingerprint: ExtensionBundleFingerprint
        var allowedIdentifiers: Set<String>
        var pin: ExtensionCodePin?
        var identity: ExtensionCodeIdentity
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
    private let state = OSAllocatedUnfairLock(initialState: State())

    public init(capacity: Int = ExtensionBundleVerdictCache.defaultCapacity) {
        self.capacity = max(1, capacity)
    }

    /// Bundles remembered right now.
    public var count: Int { state.withLock { $0.entries.count } }

    /// Forgets every verdict, so the next check of each bundle is a full one.
    public func removeAll() {
        state.withLock { $0 = State() }
    }

    func identity(forBundleAt path: String, fingerprint: ExtensionBundleFingerprint,
                  allowedIdentifiers: Set<String>, pin: ExtensionCodePin?) -> ExtensionCodeIdentity? {
        state.withLock { state in
            guard let entry = state.entries[path], entry.fingerprint == fingerprint,
                  entry.allowedIdentifiers == allowedIdentifiers, entry.pin == pin else { return nil }
            state.touch(path)
            return entry.identity
        }
    }

    func store(_ identity: ExtensionCodeIdentity, forBundleAt path: String, fingerprint: ExtensionBundleFingerprint,
               allowedIdentifiers: Set<String>, pin: ExtensionCodePin?) {
        state.withLock { state in
            state.entries[path] = Entry(fingerprint: fingerprint, allowedIdentifiers: allowedIdentifiers, pin: pin,
                                        identity: identity)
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
