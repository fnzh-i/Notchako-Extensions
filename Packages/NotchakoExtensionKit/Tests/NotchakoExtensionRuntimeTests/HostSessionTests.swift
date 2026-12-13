import Foundation
import NotchakoExtensionKit
@testable import NotchakoExtensionRuntime
import XCTest

/// Pretends to be the companion app: "running" means a server accepts connections.
final class FakeCompanion: ExtensionConnecting, ExtensionLaunching, @unchecked Sendable {
    let server: ExtensionCompanionServer
    private let lock = NSLock()
    private var running = false
    private var companionEnds: [ExtensionInMemoryTransport] = []
    private(set) var launches: [(URL, URL)] = []
    private(set) var connectAttempts = 0
    /// What a launch does: start the server, do nothing, or fail.
    var onLaunch: Behaviour = .start

    enum Behaviour { case start, nothing, fail }

    init(server: ExtensionCompanionServer = makeServer()) { self.server = server }

    var isRunning: Bool {
        get { lock.withLock { running } }
        set { lock.withLock { running = newValue } }
    }
    var launchCount: Int { lock.withLock { launches.count } }

    func launchApplication(at url: URL, backgroundURL: URL) async throws {
        let behaviour = lock.withLock { () -> Behaviour in
            launches.append((url, backgroundURL))
            return onLaunch
        }
        switch behaviour {
        case .start: isRunning = true
        case .nothing: break
        case .fail: throw ExtensionError.unavailable("No such app.")
        }
    }

    func connect(directory: URL, socketName: String) throws -> any ExtensionTransport {
        lock.withLock { connectAttempts += 1 }
        guard isRunning else { throw ExtensionSocketError.nothingListening }
        let (hostEnd, companionEnd) = ExtensionInMemoryTransport.pair()
        lock.withLock { companionEnds.append(companionEnd) }
        server.accept(companionEnd)
        return hostEnd
    }

    /// The companion process dies: connections drop without a goodbye.
    func crash() {
        let ends = lock.withLock { () -> [ExtensionInMemoryTransport] in
            running = false
            defer { companionEnds = [] }
            return companionEnds
        }
        ends.forEach { $0.close() }
    }
}

final class HostSessionTests: XCTestCase {
    private var root: URL!
    private var app: URL!

    override func setUpWithError() throws {
        root = try shortTemporaryDirectory()
        app = try makeBundle(in: root, manifest: try ExtensionJSON.encode(testManifest()))
    }
    override func tearDown() { removeDirectory(root) }

    private func makeSession(_ companion: FakeCompanion, registry: ExtensionRegistry, clock: ManualClock,
                             needed: Box<Bool>) -> ExtensionHostSession {
        ExtensionHostSession(descriptor: testDescriptor, host: testHost, registry: registry,
                             locator: FakeLocator(apps: ["dev.fnsh.test": app]), launcher: companion,
                             validator: trustingValidator, socketDirectory: { URL(fileURLWithPath: "ipc") },
                             acceptedEventTopics: ["test.levels"], options: ExtensionConnectionOptions(clock: clock),
                             connector: companion, isNeeded: { needed.value })
    }

    func testNothingStartsUntilNeededThenLaunchesInTheBackground() async throws {
        let companion = FakeCompanion()
        let clock = ManualClock()
        let registry = ExtensionRegistry(descriptors: [testDescriptor])
        registry.setPreference(testDescriptor.id, .enabled)
        let session = makeSession(companion, registry: registry, clock: clock, needed: Box(true))
        try? await Task.sleep(nanoseconds: 20_000_000)
        XCTAssertEqual(companion.launchCount, 0)
        XCTAssertEqual(companion.connectAttempts, 0)
        XCTAssertEqual(clock.sleeperCount, 0, "No timer before anything is needed.")

        let connecting = Task { try await session.ensureConnected() }
        await advance(clock, step: ExtensionRuntime.connectRetryInterval) { companion.isRunning && companion.connectAttempts >= 2 }
        let connection = try await connecting.value
        XCTAssertEqual(companion.launchCount, 1)
        XCTAssertEqual(companion.launches.first?.1.absoluteString, "notchako-test://background")
        XCTAssertEqual(companion.launches.first?.0.lastPathComponent, "Test.app")
        XCTAssertEqual(connection.manifest.id, testDescriptor.id)
        XCTAssertEqual(registry.state(of: testDescriptor.id), .ready)

        // A second call reuses the live connection.
        let again = try await session.ensureConnected()
        XCTAssertTrue(again === connection)
        XCTAssertEqual(companion.launchCount, 1)

        var events = session.events.makeAsyncIterator()
        let first = await events.next()
        XCTAssertEqual(first, .connected(manifest: testManifest(), status: readyStatus))
        companion.server.updateStatus(ExtensionStatusReport(state: .active))
        let status = await events.next()
        guard case .event(let event) = status else { return XCTFail("\(String(describing: status))") }
        XCTAssertEqual(event.topic, ExtensionStatusReport.topic)
        XCTAssertEqual(registry.state(of: testDescriptor.id), .active)

        await session.disconnect(.hostQuit)
        let awaited1 = await events.next()
        XCTAssertEqual(awaited1, .disconnected(.goodbye(.hostQuit, fromPeer: false)))
        await waitUntil { registry.record(for: testDescriptor.id)?.lifecycle.link == .idle }
        XCTAssertEqual(clock.sleeperCount, 0, "No timer once disconnected.")
    }

    func testAlreadyRunningCompanionIsNotLaunchedAgain() async throws {
        let companion = FakeCompanion()
        companion.isRunning = true
        let session = makeSession(companion, registry: ExtensionRegistry(descriptors: [testDescriptor]),
                                  clock: ManualClock(), needed: Box(true))
        _ = try await session.ensureConnected()
        XCTAssertEqual(companion.launchCount, 0)
        await session.disconnect(.hostQuit)
    }

    func testLaunchTimeout() async throws {
        let companion = FakeCompanion()
        companion.onLaunch = .nothing
        let clock = ManualClock()
        let registry = ExtensionRegistry(descriptors: [testDescriptor])
        registry.setPreference(testDescriptor.id, .enabled)
        let session = makeSession(companion, registry: registry, clock: clock, needed: Box(true))
        let connecting = Task { try await session.ensureConnected() }
        let done = Box(false)
        Task { _ = try? await connecting.value; done.value = true }
        await advance(clock, step: ExtensionRuntime.connectRetryInterval) { done.value }
        await assertThrows(.timeout(.launch)) { try await connecting.value }
        XCTAssertEqual(companion.launchCount, 1)
        let attempts = Int(ExtensionRuntime.launchTimeout / ExtensionRuntime.connectRetryInterval)
        XCTAssertGreaterThanOrEqual(companion.connectAttempts, attempts)
        XCTAssertEqual(registry.state(of: testDescriptor.id), .error)
        XCTAssertEqual(registry.record(for: testDescriptor.id)?.lastError, .timeout(.launch))
    }

    func testFailedLaunchIsReported() async throws {
        let companion = FakeCompanion()
        companion.onLaunch = .fail
        let session = makeSession(companion, registry: ExtensionRegistry(descriptors: [testDescriptor]),
                                  clock: ManualClock(), needed: Box(true))
        await assertThrows(.launchFailed("No such app.")) { try await session.ensureConnected() }
    }

    func testMissingAppIsNeverLaunched() async throws {
        let companion = FakeCompanion()
        let registry = ExtensionRegistry(descriptors: [testDescriptor])
        let session = ExtensionHostSession(descriptor: testDescriptor, host: testHost, registry: registry,
                                           locator: FakeLocator(apps: [:]), launcher: companion, validator: trustingValidator,
                                           socketDirectory: { URL(fileURLWithPath: "ipc") }, connector: companion,
                                           isNeeded: { true })
        await assertThrows(.notInstalled) { try await session.ensureConnected() }
        XCTAssertEqual(companion.launchCount, 0)
        XCTAssertEqual(registry.state(of: testDescriptor.id), .notInstalled)
    }

    func testUntrustedAppIsNeverLaunched() async throws {
        let companion = FakeCompanion()
        let registry = ExtensionRegistry(descriptors: [testDescriptor])
        let session = ExtensionHostSession(descriptor: testDescriptor, host: testHost, registry: registry,
                                           locator: FakeLocator(apps: ["dev.fnsh.test": app]), launcher: companion,
                                           validator: ExtensionSecurityValidator(policy: .release, inspector: FakeInspector.unsignedPeers),
                                           socketDirectory: { URL(fileURLWithPath: "ipc") }, connector: companion,
                                           isNeeded: { true })
        await assertThrows(.untrusted(.unsigned)) { try await session.ensureConnected() }
        XCTAssertEqual(companion.launchCount, 0)
        XCTAssertEqual(registry.state(of: testDescriptor.id), .error)
    }

    func testCrashCleansUpAndReconnectsWhileNeeded() async throws {
        let companion = FakeCompanion()
        companion.isRunning = true
        let clock = ManualClock()
        let registry = ExtensionRegistry(descriptors: [testDescriptor])
        registry.setPreference(testDescriptor.id, .enabled)
        let session = makeSession(companion, registry: registry, clock: clock, needed: Box(true))
        let first = try await session.ensureConnected()
        var events = session.events.makeAsyncIterator()
        _ = await events.next()

        companion.crash()
        let awaited2 = await events.next()
        XCTAssertEqual(awaited2, .disconnected(.lost(.disconnected)))
        await waitUntil { registry.state(of: testDescriptor.id) == .disconnected }
        let current = await session.currentConnection
        XCTAssertNil(current)
        XCTAssertThrowsError(try first.send(ExtensionCommand(topic: "kit.lifecycle")))

        companion.isRunning = true
        clock.advance(by: ExtensionRuntime.reconnectBaseDelay)
        let reconnected = await waitUntil { await session.currentConnection != nil }
        XCTAssertTrue(reconnected)
        let second = await session.currentConnection
        XCTAssertNotEqual(second?.session, first.session)
        XCTAssertEqual(registry.state(of: testDescriptor.id), .ready)
        await session.disconnect(.hostQuit)
    }

    func testReconnectStopsWhenNoLongerNeeded() async throws {
        let companion = FakeCompanion()
        companion.isRunning = true
        let clock = ManualClock()
        let needed = Box(true)
        let registry = ExtensionRegistry(descriptors: [testDescriptor])
        registry.setPreference(testDescriptor.id, .enabled)
        let session = makeSession(companion, registry: registry, clock: clock, needed: needed)
        _ = try await session.ensureConnected()
        companion.crash()
        await waitUntil { await session.isReconnecting }
        needed.value = false
        clock.advance(by: ExtensionRuntime.reconnectBaseDelay)
        await waitUntil { await !session.isReconnecting }
        let reconnecting = await session.isReconnecting
        XCTAssertFalse(reconnecting)
        XCTAssertEqual(companion.launchCount, 0)
        XCTAssertEqual(companion.connectAttempts, 1)
        XCTAssertEqual(registry.state(of: testDescriptor.id), .ready, "Not needed, so simply not running.")
        XCTAssertEqual(clock.sleeperCount, 0)
    }

    func testReconnectBacksOffAndGivesUp() async throws {
        let companion = FakeCompanion()
        companion.isRunning = true
        let clock = ManualClock()
        let registry = ExtensionRegistry(descriptors: [testDescriptor])
        registry.setPreference(testDescriptor.id, .enabled)
        let session = makeSession(companion, registry: registry, clock: clock, needed: Box(true))
        _ = try await session.ensureConnected()
        companion.onLaunch = .fail
        companion.crash()
        await waitUntil { await session.isReconnecting }

        // Delays double: 1, 2, 4, 8. Nothing happens before each delay is over.
        var delay = ExtensionRuntime.reconnectBaseDelay
        for attempt in 1...ExtensionRuntime.reconnectAttempts {
            await waitUntil { clock.sleeperCount == 1 }
            clock.advance(by: delay - 0.01)
            try? await Task.sleep(nanoseconds: 10_000_000)
            XCTAssertEqual(companion.launchCount, attempt - 1)
            clock.advance(by: 0.01)
            await waitUntil { companion.launchCount == attempt }
            XCTAssertEqual(companion.launchCount, attempt)
            delay = min(delay * 2, ExtensionRuntime.reconnectMaximumDelay)
        }
        await waitUntil { await !session.isReconnecting }
        let reconnecting = await session.isReconnecting
        XCTAssertFalse(reconnecting, "The retry budget is spent.")
        clock.advance(by: 1_000)
        try? await Task.sleep(nanoseconds: 20_000_000)
        XCTAssertEqual(companion.launchCount, ExtensionRuntime.reconnectAttempts)
        XCTAssertEqual(registry.state(of: testDescriptor.id), .error)
    }

    func testCallerDisconnectDoesNotReconnect() async throws {
        let companion = FakeCompanion()
        companion.isRunning = true
        let clock = ManualClock()
        let session = makeSession(companion, registry: ExtensionRegistry(descriptors: [testDescriptor]), clock: clock,
                                  needed: Box(true))
        _ = try await session.ensureConnected()
        await session.disconnect(.disabled)
        try? await Task.sleep(nanoseconds: 20_000_000)
        let reconnecting = await session.isReconnecting
        XCTAssertFalse(reconnecting)
        XCTAssertEqual(clock.sleeperCount, 0)
    }

    // MARK: Something else on the socket

    /// The app on disk passes, but the process on its socket does not.
    private func impostorValidator() -> ExtensionSecurityValidator {
        ExtensionSecurityValidator(policy: .release,
                                   inspector: FakeInspector(own: FakeInspector.trusting.own,
                                                            peer: FakeInspector.unsignedPeers.peer,
                                                            bundle: FakeInspector.trusting.bundle))
    }

    func testAnUntrustedProcessOnTheSocketIsAVisibleFailure() async throws {
        let companion = FakeCompanion()
        companion.isRunning = true
        let registry = ExtensionRegistry(descriptors: [testDescriptor])
        registry.setPreference(testDescriptor.id, .enabled)
        let session = ExtensionHostSession(descriptor: testDescriptor, host: testHost, registry: registry,
                                           locator: FakeLocator(apps: ["dev.fnsh.test": app]), launcher: companion,
                                           validator: impostorValidator(), socketDirectory: { URL(fileURLWithPath: "ipc") },
                                           connector: companion, isNeeded: { true })
        await assertThrows(.untrusted(.unexpectedPeer)) { try await session.ensureConnected() }
        let record = try XCTUnwrap(registry.record(for: testDescriptor.id))
        XCTAssertEqual(record.state, .error)
        XCTAssertEqual(record.lastError, .untrusted(.unexpectedPeer))
        XCTAssertEqual(record.lifecycle.installation, .present, "The app on disk is still fine.")
        XCTAssertEqual(companion.launchCount, 0)

        // The next attempt finds the app trusted again but keeps the failure
        // until a connection succeeds.
        await assertThrows(.untrusted(.unexpectedPeer)) { try await session.ensureConnected() }
        XCTAssertEqual(registry.record(for: testDescriptor.id)?.lastError, .untrusted(.unexpectedPeer))
    }

    func testAFailedConnectionAfterAnImpostorClearsOnSuccess() async throws {
        let companion = FakeCompanion()
        companion.isRunning = true
        let registry = ExtensionRegistry(descriptors: [testDescriptor])
        registry.setPreference(testDescriptor.id, .enabled)
        registry.setFailure(testDescriptor.id, .untrusted(.unexpectedPeer))
        let session = makeSession(companion, registry: registry, clock: ManualClock(), needed: Box(true))
        _ = try await session.ensureConnected()
        XCTAssertNil(registry.record(for: testDescriptor.id)?.lastError)
        XCTAssertEqual(registry.state(of: testDescriptor.id), .ready)
        await session.disconnect(.hostQuit)
    }

    // MARK: Decoding

    func testDecodeCountsSchemaFailuresAgainstTheLiveConnection() async throws {
        let companion = FakeCompanion()
        companion.isRunning = true
        let session = makeSession(companion, registry: ExtensionRegistry(descriptors: [testDescriptor]),
                                  clock: ManualClock(), needed: Box(false))
        let live = try await session.ensureConnected()
        let good = try ExtensionEvent(readyStatus)
        let decoded = await session.decode(good, as: ExtensionStatusReport.self)
        XCTAssertEqual(decoded, readyStatus)
        XCTAssertEqual(live.channel.schemaFailureCount, 0)

        let bad = ExtensionEvent(topic: ExtensionStatusReport.topic, payload: Data("{}".utf8))
        for count in 1..<ExtensionRuntime.violationLimit {
            let nothing = await session.decode(bad, as: ExtensionStatusReport.self)
            XCTAssertNil(nothing)
            XCTAssertEqual(live.channel.schemaFailureCount, count)
            XCTAssertNil(live.currentEnd)
        }
        _ = await session.decode(bad, as: ExtensionStatusReport.self)
        let end = await live.end
        XCTAssertEqual(end, .lost(.protocolViolation("Too many messages failed validation.")))
    }
}
