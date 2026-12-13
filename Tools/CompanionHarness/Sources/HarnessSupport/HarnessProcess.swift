import Darwin
import Dispatch
import Foundation
import NotchakoExtensionKit
import NotchakoExtensionRuntime
import os

/// Exit statuses, so a test can tell why a harness ended.
public enum HarnessExit: Int32, Sendable {
    /// Quit the way the app would: idle, a goodbye, `shutdown`, or a signal.
    case finished = 0
    /// Bad arguments, a missing socket folder, or a release build.
    case usage = 2
    /// Another copy holds the socket (the single-instance rule).
    case anotherCopyRunning = 3
    /// Listening failed for another reason (manifest, socket folder).
    case couldNotListen = 4
}

/// One line per lifecycle event on standard error: `<tool> <event> [key=value…]`.
/// Lines are written whole and flushed at once, so a reader sees them in order
/// even when the process is killed right after.
public final class HarnessLog: Sendable {
    public let tool: String
    private let lock = OSAllocatedUnfairLock()

    public init(tool: String) { self.tool = tool }

    public func emit(_ event: String, _ fields: String...) {
        let line = ([tool, event] + fields).joined(separator: " ") + "\n"
        lock.withLock {
            FileHandle.standardError.write(Data(line.utf8))
        }
    }

    /// Logs the end and exits.
    public func exit(_ status: HarnessExit, _ reason: String) -> Never {
        emit("exit", "status=\(status.rawValue)", "reason=\(reason)")
        Darwin.exit(status.rawValue)
    }
}

/// Termination signals, delivered on the main queue instead of killing the
/// process, so the harness can say goodbye like an app that the user quits.
@MainActor
public final class HarnessSignals {
    private var sources: [DispatchSourceSignal] = []

    public init() {}

    public func onTermination(_ handler: @escaping @MainActor (String) -> Void) {
        for (number, name) in [(SIGTERM, "TERM"), (SIGINT, "INT"), (SIGHUP, "HUP")] {
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
            source.setEventHandler { MainActor.assumeIsolated { handler(name) } }
            source.resume()
            sources.append(source)
        }
    }
}

public enum HarnessManifest {
    /// Reads a manifest file, never more than the kit's size limit; without a
    /// file, the manifest of the bundle the executable sits in.
    public static func load(_ file: URL?, bundle: URL = Bundle.main.bundleURL) throws -> ExtensionManifest {
        guard let file else { return try ExtensionDiscovery.readManifest(inBundleAt: bundle) }
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        let data = try handle.read(upToCount: ExtensionManifest.maximumFileBytes + 1) ?? Data()
        guard data.count <= ExtensionManifest.maximumFileBytes else {
            throw ExtensionError.invalidManifest("The manifest is larger than \(ExtensionManifest.maximumFileBytes) bytes.")
        }
        return try ExtensionManifest.decode(data)
    }
}

#if DEBUG
public enum HarnessTrust {
    /// The kit's development policy (architecture section 11): same user, an
    /// allowed identifier when the peer has one, no signature needed. `hosts`
    /// widens the allow-list, for a test runner standing in for Notchako.
    public static func validator(allowing hosts: Set<String>) -> ExtensionSecurityValidator {
        ExtensionSecurityValidator(policy: .development(additionalIdentifiers: hosts))
    }
}
#endif
