import Darwin
import Foundation
import NotchakoExtensionKit
@testable import NotchakoExtensionRuntime
import XCTest

/// Writes a bundle with the files a fingerprint looks at: Info.plist naming
/// the executable, the executable, CodeResources and the manifest.
func makeSignedLookingBundle(in root: URL, name: String = "Test") throws -> URL {
    let app = try makeBundle(in: root, manifest: try ExtensionJSON.encode(testManifest()))
    let target = root.appendingPathComponent("\(name).app", isDirectory: true)
    if target != app { try FileManager.default.moveItem(at: app, to: target) }
    let contents = target.appendingPathComponent("Contents", isDirectory: true)
    let plist: [String: Any] = ["CFBundleExecutable": name, "CFBundleIdentifier": "dev.fnsh.test"]
    try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        .write(to: contents.appendingPathComponent("Info.plist"))
    for folder in ["MacOS", "_CodeSignature"] {
        try FileManager.default.createDirectory(at: contents.appendingPathComponent(folder, isDirectory: true),
                                                withIntermediateDirectories: true)
    }
    try Data("binary".utf8).write(to: contents.appendingPathComponent("MacOS/\(name)"))
    try Data("<plist/>".utf8).write(to: contents.appendingPathComponent("_CodeSignature/CodeResources"))
    return target
}

/// Counts how often the static bundle check and the live peer check run.
final class CountingInspector: @unchecked Sendable {
    let bundleChecks = Box(0)
    let peerChecks = Box(0)
    /// When false, every bundle is reported unsigned.
    let bundlesSigned = Box(true)

    var inspector: FakeInspector {
        FakeInspector(own: FakeInspector.trusting.own,
                      peer: { [peerChecks] _, pin in
                          peerChecks.mutate { $0 += 1 }
                          return FakeInspector.signed(pin)
                      },
                      bundle: { [bundleChecks, bundlesSigned] _, pin in
                          bundleChecks.mutate { $0 += 1 }
                          guard bundlesSigned.value else {
                              return ExtensionCodeIdentity(bundleIdentifier: nil, teamIdentifier: nil, signature: .unsigned,
                                                           satisfiesPinnedRequirement: false)
                          }
                          return FakeInspector.signed(pin, userID: nil)
                      })
    }
}

final class BundleVerdictCacheTests: XCTestCase {
    private var root: URL!
    override func setUpWithError() throws { root = try shortTemporaryDirectory() }
    override func tearDown() { removeDirectory(root) }

    private func discovery(_ app: URL, _ validator: ExtensionSecurityValidator) -> ExtensionDiscovery {
        ExtensionDiscovery(locator: FakeLocator(apps: ["dev.fnsh.test": app]), validator: validator,
                           hostVersion: testHost.version)
    }

    func testAnUnchangedBundleIsCheckedOnce() async throws {
        let app = try makeSignedLookingBundle(in: root)
        let counter = CountingInspector()
        let discovery = discovery(app, ExtensionSecurityValidator(policy: .release, inspector: counter.inspector))
        for _ in 0..<5 { _ = try await discovery.discover(testDescriptor) }
        XCTAssertEqual(counter.bundleChecks.value, 1)
    }

    func testAChangedExecutableIsCheckedAgain() async throws {
        let app = try makeSignedLookingBundle(in: root)
        let counter = CountingInspector()
        let discovery = discovery(app, ExtensionSecurityValidator(policy: .release, inspector: counter.inspector))
        _ = try await discovery.discover(testDescriptor)
        try Data("another binary".utf8).write(to: app.appendingPathComponent("Contents/MacOS/Test"))
        _ = try await discovery.discover(testDescriptor)
        _ = try await discovery.discover(testDescriptor)
        XCTAssertEqual(counter.bundleChecks.value, 2)
    }

    func testAFailedCheckIsNeverRemembered() async throws {
        let app = try makeSignedLookingBundle(in: root)
        let counter = CountingInspector()
        counter.bundlesSigned.value = false
        let discovery = discovery(app, ExtensionSecurityValidator(policy: .release, inspector: counter.inspector))
        for _ in 0..<3 {
            await assertThrows(.untrusted(.unsigned)) { try await discovery.discover(testDescriptor) }
        }
        XCTAssertEqual(counter.bundleChecks.value, 3)
        counter.bundlesSigned.value = true
        _ = try await discovery.discover(testDescriptor)
        _ = try await discovery.discover(testDescriptor)
        XCTAssertEqual(counter.bundleChecks.value, 4)
    }

    func testTheLivePeerIsCheckedOnEveryConnection() async throws {
        let app = try makeSignedLookingBundle(in: root)
        let counter = CountingInspector()
        let validator = ExtensionSecurityValidator(policy: .release, inspector: counter.inspector)
        let companion = FakeCompanion()
        companion.isRunning = true
        let session = ExtensionHostSession(
            descriptor: testDescriptor, host: testHost, registry: ExtensionRegistry(descriptors: [testDescriptor]),
            locator: FakeLocator(apps: ["dev.fnsh.test": app]), launcher: companion, validator: validator,
            socketDirectory: { URL(fileURLWithPath: "ipc") }, options: ExtensionConnectionOptions(clock: ManualClock()),
            connector: companion, isNeeded: { false })
        for _ in 0..<3 {
            _ = try await session.ensureConnected()
            await session.disconnect(.hostQuit)
        }
        XCTAssertEqual(counter.bundleChecks.value, 1)
        XCTAssertEqual(counter.peerChecks.value, 3)
    }

    private func validate(_ validator: ExtensionSecurityValidator, _ app: URL,
                          allowed: Set<String> = ["dev.fnsh.test"]) throws {
        try validator.validateBundle(at: app, allowedIdentifiers: allowed)
    }

    func testEveryFingerprintedFileInvalidates() throws {
        let app = try makeSignedLookingBundle(in: root)
        let counter = CountingInspector()
        let validator = ExtensionSecurityValidator(policy: .release, inspector: counter.inspector)
        try validate(validator, app)
        var expected = 1
        for file in ["Contents/Info.plist", "Contents/MacOS/Test", "Contents/_CodeSignature/CodeResources"] {
            let url = app.appendingPathComponent(file)
            // Same size, same bytes, new file: only the file identity differs.
            try Data(contentsOf: url).write(to: url, options: .atomic)
            try validate(validator, app)
            try validate(validator, app)
            expected += 1
            XCTAssertEqual(counter.bundleChecks.value, expected, file)
        }
    }

    func testNewDatesAloneKeepTheVerdict() throws {
        // The fingerprint reads no file dates (they are a required-reason API
        // outside this app's containers), so touching files changes nothing.
        let app = try makeSignedLookingBundle(in: root)
        let counter = CountingInspector()
        let validator = ExtensionSecurityValidator(policy: .release, inspector: counter.inspector)
        try validate(validator, app)
        let later = [timespec(tv_sec: 2_000_000_000, tv_nsec: 0), timespec(tv_sec: 2_000_000_000, tv_nsec: 0)]
        for file in ["", "Contents", "Contents/MacOS", "Contents/Info.plist", "Contents/MacOS/Test",
                     "Contents/_CodeSignature/CodeResources"] {
            XCTAssertEqual(utimensat(AT_FDCWD, app.appendingPathComponent(file).path, later, 0), 0, file)
        }
        try validate(validator, app)
        XCTAssertEqual(counter.bundleChecks.value, 1)
    }

    func testAnInPlaceEditOfTheSealedFilesIsCheckedAgain() throws {
        let app = try makeSignedLookingBundle(in: root)
        let counter = CountingInspector()
        let validator = ExtensionSecurityValidator(policy: .release, inspector: counter.inspector)
        try validate(validator, app)
        var expected = 1
        for file in ["Contents/_CodeSignature/CodeResources", "Contents/Info.plist"] {
            // Same file, same size, different bytes: the last byte becomes a space.
            let handle = try FileHandle(forWritingTo: app.appendingPathComponent(file))
            try handle.seek(toOffset: try handle.seekToEnd() - 1)
            try handle.write(contentsOf: Data(" ".utf8))
            try handle.close()
            try validate(validator, app)
            try validate(validator, app)
            expected += 1
            XCTAssertEqual(counter.bundleChecks.value, expected, file)
        }
    }

    func testAVerdictExpiresAfterItsMaximumAge() throws {
        let app = try makeSignedLookingBundle(in: root)
        let counter = CountingInspector()
        let clock = ManualClock()
        let cache = ExtensionBundleVerdictCache(clock: clock)
        XCTAssertEqual(cache.maximumAge, 600)
        let validator = ExtensionSecurityValidator(policy: .release, inspector: counter.inspector, bundleVerdicts: cache)
        try validate(validator, app)
        // A sealed resource edited in place keeps every fingerprinted file as it was.
        let manifest = app.appendingPathComponent("Contents/Resources/manifest.json")
        let handle = try FileHandle(forWritingTo: manifest)
        try handle.write(contentsOf: Data(" ".utf8))
        try handle.close()
        clock.advance(by: 599)
        try validate(validator, app)
        XCTAssertEqual(counter.bundleChecks.value, 1)
        clock.advance(by: 1)
        try validate(validator, app)
        XCTAssertEqual(counter.bundleChecks.value, 2, "Ten minutes on, the check is a full one again.")
        try validate(validator, app)
        XCTAssertEqual(counter.bundleChecks.value, 2, "And the fresh verdict is kept.")
    }

    func testAnExpiredVerdictNoLongerHidesAFailingCheck() throws {
        let app = try makeSignedLookingBundle(in: root)
        let counter = CountingInspector()
        let clock = ManualClock()
        let cache = ExtensionBundleVerdictCache(maximumAge: 10, clock: clock)
        let validator = ExtensionSecurityValidator(policy: .release, inspector: counter.inspector, bundleVerdicts: cache)
        try validate(validator, app)
        // Something the fingerprint cannot see broke the signature.
        counter.bundlesSigned.value = false
        clock.advance(by: 9)
        XCTAssertNoThrow(try validate(validator, app))
        clock.advance(by: 1)
        XCTAssertThrowsError(try validate(validator, app))
        XCTAssertEqual(cache.count, 0)
        XCTAssertThrowsError(try validate(validator, app))
        XCTAssertEqual(counter.bundleChecks.value, 3)
    }

    func testASymbolicLinkInTheFingerprintIsNeverCached() throws {
        let app = try makeSignedLookingBundle(in: root)
        let plist = app.appendingPathComponent("Contents/Info.plist")
        let elsewhere = root.appendingPathComponent("Info.plist")
        try FileManager.default.moveItem(at: plist, to: elsewhere)
        XCTAssertEqual(symlink(elsewhere.path, plist.path), 0)
        XCTAssertNil(ExtensionBundleFingerprint(bundleAt: app))
    }

    func testABundleReplacedWithAnIdenticalCopyIsCheckedAgain() throws {
        let app = try makeSignedLookingBundle(in: root)
        let counter = CountingInspector()
        let validator = ExtensionSecurityValidator(policy: .release, inspector: counter.inspector)
        try validate(validator, app)
        let copy = root.appendingPathComponent("Copy.app")
        try FileManager.default.copyItem(at: app, to: copy)
        try FileManager.default.removeItem(at: app)
        try FileManager.default.moveItem(at: copy, to: app)
        try validate(validator, app)
        XCTAssertEqual(counter.bundleChecks.value, 2)
    }

    func testABundleWithoutAFingerprintIsNeverCached() throws {
        let app = try makeSignedLookingBundle(in: root)
        try FileManager.default.removeItem(at: app.appendingPathComponent("Contents/_CodeSignature/CodeResources"))
        let counter = CountingInspector()
        let validator = ExtensionSecurityValidator(policy: .release, inspector: counter.inspector)
        for _ in 0..<3 { try validate(validator, app) }
        XCTAssertEqual(counter.bundleChecks.value, 3)
        XCTAssertEqual(validator.bundleVerdicts?.count, 0)
    }

    func testAnExecutableNameThatLeavesTheBundleIsRefused() throws {
        let app = try makeSignedLookingBundle(in: root)
        let plist: [String: Any] = ["CFBundleExecutable": "../MacOS/Test"]
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            .write(to: app.appendingPathComponent("Contents/Info.plist"))
        XCTAssertNil(ExtensionBundleFingerprint(bundleAt: app))
    }

    func testWithoutACacheEveryCheckIsFull() throws {
        let app = try makeSignedLookingBundle(in: root)
        let counter = CountingInspector()
        let validator = ExtensionSecurityValidator(policy: .release, inspector: counter.inspector, bundleVerdicts: nil)
        for _ in 0..<3 { try validate(validator, app) }
        XCTAssertEqual(counter.bundleChecks.value, 3)
    }

    func testRemoveAllForgetsEveryVerdict() throws {
        let app = try makeSignedLookingBundle(in: root)
        let counter = CountingInspector()
        let validator = ExtensionSecurityValidator(policy: .release, inspector: counter.inspector)
        try validate(validator, app)
        XCTAssertEqual(validator.bundleVerdicts?.count, 1)
        validator.bundleVerdicts?.removeAll()
        XCTAssertEqual(validator.bundleVerdicts?.count, 0)
        try validate(validator, app)
        XCTAssertEqual(counter.bundleChecks.value, 2)
    }

    func testAVerdictIsOnlyReusedForTheSameAllowList() throws {
        let app = try makeSignedLookingBundle(in: root)
        let counter = CountingInspector()
        let validator = ExtensionSecurityValidator(policy: .release, inspector: counter.inspector)
        try validate(validator, app)
        // The fake signs as whatever is allowed, so this passes too, but on its own check.
        try validate(validator, app, allowed: ["dev.fnsh.other"])
        try validate(validator, app)
        XCTAssertEqual(counter.bundleChecks.value, 3)
    }

    func testTheCacheIsBoundedAndDropsTheLeastRecentlyUsed() throws {
        let cache = ExtensionBundleVerdictCache(capacity: 2)
        let counter = CountingInspector()
        let validator = ExtensionSecurityValidator(policy: .release, inspector: counter.inspector, bundleVerdicts: cache)
        let apps = try ["A", "B", "C"].map { name -> URL in
            let folder = root.appendingPathComponent(name, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            return try makeSignedLookingBundle(in: folder)
        }
        try validate(validator, apps[0])
        try validate(validator, apps[1])
        try validate(validator, apps[0])  // A is now the most recent.
        try validate(validator, apps[2])  // Pushes out B.
        XCTAssertEqual(cache.count, 2)
        XCTAssertEqual(counter.bundleChecks.value, 3)
        try validate(validator, apps[0])
        try validate(validator, apps[2])
        XCTAssertEqual(counter.bundleChecks.value, 3)
        try validate(validator, apps[1])
        XCTAssertEqual(counter.bundleChecks.value, 4)
        XCTAssertEqual(cache.count, 2)
    }

    func testConcurrentChecksAreSafe() async throws {
        let app = try makeSignedLookingBundle(in: root)
        let counter = CountingInspector()
        let validator = ExtensionSecurityValidator(policy: .release, inspector: counter.inspector)
        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<64 {
                group.addTask { try validator.validateBundle(at: app, allowedIdentifiers: ["dev.fnsh.test"]) }
            }
            try await group.waitForAll()
        }
        XCTAssertGreaterThanOrEqual(counter.bundleChecks.value, 1)
        XCTAssertLessThanOrEqual(counter.bundleChecks.value, 64)
        let settled = counter.bundleChecks.value
        try validate(validator, app)
        XCTAssertEqual(counter.bundleChecks.value, settled)
    }
}
