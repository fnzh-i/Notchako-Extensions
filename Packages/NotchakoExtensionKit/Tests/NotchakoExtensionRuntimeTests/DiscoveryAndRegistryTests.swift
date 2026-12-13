import Darwin
import Foundation
import NotchakoExtensionKit
@testable import NotchakoExtensionRuntime
import XCTest

struct FakeLocator: ExtensionLocating {
    var apps: [String: URL]
    func applicationURL(forBundleIdentifier bundleIdentifier: String) async -> URL? { apps[bundleIdentifier] }
}

/// Writes `Name.app/Contents/Resources/manifest.json`.
func makeBundle(in root: URL, manifest: Data?) throws -> URL {
    let app = root.appendingPathComponent("Test.app", isDirectory: true)
    let resources = app.appendingPathComponent("Contents/Resources", isDirectory: true)
    try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
    if let manifest { try manifest.write(to: resources.appendingPathComponent("manifest.json")) }
    return app
}

final class DiscoveryTests: XCTestCase {
    private var root: URL!
    override func setUpWithError() throws { root = try shortTemporaryDirectory() }
    override func tearDown() { removeDirectory(root) }

    private func discover(_ manifest: Data?, validator: ExtensionSecurityValidator = trustingValidator) async throws
        -> ExtensionDiscoveryRecord {
        let app = try makeBundle(in: root, manifest: manifest)
        let discovery = ExtensionDiscovery(locator: FakeLocator(apps: ["dev.fnsh.test": app]), validator: validator,
                                           hostVersion: testHost.version)
        return try await discovery.discover(testDescriptor)
    }

    private func json(_ manifest: ExtensionManifest) throws -> Data { try ExtensionJSON.encode(manifest) }

    func testMissingApp() async {
        let discovery = ExtensionDiscovery(locator: FakeLocator(apps: [:]), validator: trustingValidator,
                                           hostVersion: testHost.version)
        await assertThrows(.notInstalled) { try await discovery.discover(testDescriptor) }
    }

    func testMissingManifest() async {
        await assertThrows(.invalidManifest("The manifest is missing.")) { try await self.discover(nil) }
    }

    func testOversizeManifest() async {
        let big = Data(repeating: 0x20, count: ExtensionManifest.maximumFileBytes + 1)
        await assertThrows(.invalidManifest("The manifest is larger than \(ExtensionManifest.maximumFileBytes) bytes.")) {
            try await self.discover(big)
        }
    }

    func testInvalidManifest() async throws {
        await assertThrows(.invalidManifest("The manifest is not valid JSON for this format.")) {
            try await self.discover(Data("{\"id\":".utf8))
        }
        var bad = testManifest()
        bad.name = ""
        await assertThrows(.invalidManifest("name must be 1 to 64 printable characters.")) {
            try await self.discover(try self.json(bad))
        }
    }

    func testSymlinkedManifestIsNotFollowed() async throws {
        let outside = root.appendingPathComponent("outside.json")
        try json(testManifest()).write(to: outside)
        let app = try makeBundle(in: root, manifest: nil)
        XCTAssertEqual(symlink(outside.path, app.appendingPathComponent("Contents/Resources/manifest.json").path), 0)
        XCTAssertThrowsError(try ExtensionDiscovery.readManifest(inBundleAt: app)) { error in
            XCTAssertEqual(error as? ExtensionError, .invalidManifest("The manifest is a symbolic link."))
        }
    }

    func testAManifestThatIsNotAPlainFileIsRefused() throws {
        let app = try makeBundle(in: root, manifest: nil)
        try FileManager.default.createDirectory(at: app.appendingPathComponent("Contents/Resources/manifest.json"),
                                                withIntermediateDirectories: false)
        XCTAssertThrowsError(try ExtensionDiscovery.readManifest(inBundleAt: app)) { error in
            XCTAssertEqual(error as? ExtensionError, .invalidManifest("The manifest is not a plain file."))
        }
    }

    func testAManifestOfExactlyTheLimitIsRead() throws {
        var manifest = try json(testManifest())
        manifest.append(Data(repeating: 0x20, count: ExtensionManifest.maximumFileBytes - manifest.count))
        let app = try makeBundle(in: root, manifest: manifest)
        XCTAssertEqual(try ExtensionDiscovery.readManifest(inBundleAt: app).id, testDescriptor.id)
    }

    func testSymlinkedResourcesFolderIsNotFollowed() throws {
        let elsewhere = root.appendingPathComponent("elsewhere", isDirectory: true)
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        try json(testManifest()).write(to: elsewhere.appendingPathComponent("manifest.json"))
        let app = root.appendingPathComponent("Linked.app/Contents", isDirectory: true)
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        XCTAssertEqual(symlink(elsewhere.path, app.appendingPathComponent("Resources").path), 0)
        XCTAssertThrowsError(try ExtensionDiscovery.readManifest(inBundleAt: app.deletingLastPathComponent()))
    }

    func testIdentifierMismatch() async throws {
        let record = try await discover(try json(testManifest(id: "dev.fnsh.other")))
        XCTAssertEqual(record.compatibility, .incompatible(.identifierMismatch))
    }

    func testTooOld() async throws {
        let record = try await discover(try json(testManifest(version: ExtensionVersion(0, 5, 0))))
        XCTAssertEqual(record.compatibility, .updateRequired(.extensionVersionBelowMinimum(ExtensionVersion(1))))
        XCTAssertEqual(record.version, ExtensionVersion(0, 5, 0))
    }

    func testCompatible() async throws {
        let record = try await discover(try json(testManifest(version: ExtensionVersion(1, 2, 3))))
        XCTAssertEqual(record.compatibility, .compatible)
        XCTAssertEqual(record.version, ExtensionVersion(1, 2, 3))
        XCTAssertEqual(record.manifest.id, testDescriptor.id)
        XCTAssertEqual(record.location.lastPathComponent, "Test.app")
        XCTAssertEqual(record.identity.teamIdentifier, testTeam)
    }

    func testUntrustedAppIsRejectedBeforeItsManifestIsRead() async throws {
        let validator = ExtensionSecurityValidator(policy: .release, inspector: FakeInspector.unsignedPeers)
        // The manifest is broken on purpose: the signature check must fail first.
        await assertThrows(.untrusted(.unsigned)) { try await self.discover(Data("nope".utf8), validator: validator) }
    }
}

final class RegistryTests: XCTestCase {
    private let id = testDescriptor.id

    private func found(_ compatibility: ExtensionCompatibility = .compatible,
                       version: ExtensionVersion = ExtensionVersion(1)) -> ExtensionDiscoveryRecord {
        ExtensionDiscoveryRecord(location: URL(fileURLWithPath: "Test.app"), version: version,
                                 manifest: testManifest(version: version),
                                 identity: FakeInspector.signed(nil), compatibility: compatibility)
    }

    func testEveryFactMapsToItsState() {
        let registry = ExtensionRegistry(descriptors: [testDescriptor, testDescriptor])
        XCTAssertEqual(registry.snapshot().count, 1, "Duplicates are ignored.")
        XCTAssertEqual(registry.state(of: id), .notInstalled)

        registry.setDiscovered(id, found())
        XCTAssertEqual(registry.state(of: id), .installed)
        registry.setPreference(id, .disabled)
        XCTAssertEqual(registry.state(of: id), .disabled)
        registry.setPreference(id, .enabled)
        XCTAssertEqual(registry.state(of: id), .ready)
        registry.setLink(id, .connecting)
        XCTAssertEqual(registry.state(of: id), .connecting)
        registry.setLink(id, .connected)
        XCTAssertEqual(registry.state(of: id), .connecting, "Connected but no report yet.")
        registry.setStatus(id, readyStatus)
        XCTAssertEqual(registry.state(of: id), .ready)
        XCTAssertEqual(registry.record(for: id)?.permissions, [.camera: .granted])
        registry.setStatus(id, ExtensionStatusReport(state: .active))
        XCTAssertEqual(registry.state(of: id), .active)
        registry.setStatus(id, ExtensionStatusReport(state: .suspended))
        XCTAssertEqual(registry.state(of: id), .suspended)
        registry.setStatus(id, ExtensionStatusReport(state: .permissionRequired, permissions: [.camera: .denied]))
        XCTAssertEqual(registry.state(of: id), .permissionRequired)
        XCTAssertEqual(registry.record(for: id)?.permissions, [.camera: .denied])
        registry.setLink(id, .lost)
        XCTAssertEqual(registry.state(of: id), .disconnected)
        registry.setLink(id, .idle)
        XCTAssertEqual(registry.state(of: id), .permissionRequired, "Stays honest after an idle quit.")
        registry.setStatus(id, ExtensionStatusReport(state: .ready))
        registry.setFailure(id, .timeout(.launch))
        XCTAssertEqual(registry.state(of: id), .error)
        XCTAssertEqual(registry.record(for: id)?.lastError, .timeout(.launch))
        registry.clearFailure(id)
        XCTAssertEqual(registry.state(of: id), .ready)
        XCTAssertNil(registry.record(for: id)?.lastError)

        registry.setCompatibility(id, .updateRequired(.apiVersionTooOld(0)))
        XCTAssertEqual(registry.state(of: id), .updateRequired)
        registry.setCompatibility(id, .incompatible(.apiVersionTooNew(9)))
        XCTAssertEqual(registry.state(of: id), .incompatible)
        registry.setCompatibility(id, .compatible)

        registry.setUntrusted(id, .teamMismatch)
        XCTAssertEqual(registry.state(of: id), .error)
        XCTAssertEqual(registry.record(for: id)?.lastError, .untrusted(.teamMismatch))
        registry.setDiscovered(id, found())
        XCTAssertEqual(registry.state(of: id), .ready)
        XCTAssertNil(registry.record(for: id)?.lastError)

        registry.setNotInstalled(id)
        XCTAssertEqual(registry.state(of: id), .notInstalled)
        XCTAssertNil(registry.record(for: id)?.manifest)
        XCTAssertEqual(registry.record(for: id)?.lifecycle.preference, .enabled, "The user's choice survives a removal.")
    }

    func testAReplacedCompanionLosesItsOldReport() {
        let registry = ExtensionRegistry(descriptors: [testDescriptor])
        registry.setDiscovered(id, found())
        registry.setPreference(id, .enabled)
        registry.setStatus(id, ExtensionStatusReport(state: .permissionRequired))
        XCTAssertEqual(registry.state(of: id), .permissionRequired)
        registry.setDiscovered(id, found(version: ExtensionVersion(1, 1)))
        XCTAssertEqual(registry.state(of: id), .ready)
        XCTAssertNil(registry.record(for: id)?.status)
    }

    func testApplyDiscoveryOutcomes() {
        let registry = ExtensionRegistry(descriptors: [testDescriptor])
        registry.applyDiscovery(id, .success(found(.updateRequired(.extensionVersionBelowMinimum(ExtensionVersion(1))))))
        XCTAssertEqual(registry.state(of: id), .updateRequired)
        registry.applyDiscovery(id, .failure(.untrusted(.unsigned)))
        XCTAssertEqual(registry.state(of: id), .error)
        registry.applyDiscovery(id, .failure(.notInstalled))
        XCTAssertEqual(registry.state(of: id), .notInstalled)
        registry.applyDiscovery(id, .success(found()))
        registry.applyDiscovery(id, .failure(.invalidManifest("x")))
        XCTAssertEqual(registry.record(for: id)?.lastError, .invalidManifest("x"))
    }

    func testChangeStreamDelivers() async {
        let registry = ExtensionRegistry(descriptors: [testDescriptor])
        var changes = registry.changes().makeAsyncIterator()
        let initial = await changes.next()
        XCTAssertEqual(initial?.records.first?.state, .notInstalled)
        registry.setDiscovered(id, found())
        let next = await changes.next()
        XCTAssertEqual(next?.changed, id)
        XCTAssertEqual(next?.records.first?.state, .installed)

        // No change, no notification; a slow observer only sees the newest snapshot.
        registry.setLink(id, .idle)
        registry.setPreference(id, .enabled)
        registry.setPreference(id, .disabled)
        let latest = await changes.next()
        XCTAssertEqual(latest?.records.first?.state, .disabled)
    }
}
