import Foundation
import NotchakoExtensionKit
@testable import NotchakoExtensionRuntime
import XCTest

final class HandshakeTests: XCTestCase {
    func testHandshakeInMemorySucceeds() async throws {
        let connected = Box<ExtensionCompanionServer.HostInfo?>(nil)
        let server = makeServer(onHostConnected: { connected.value = $0 })
        let connection = try await openInMemory(to: server)
        XCTAssertEqual(connection.manifest, testManifest())
        XCTAssertEqual(connection.initialStatus, readyStatus)
        XCTAssertNotEqual(connection.session, ExtensionFrame.noSession)
        XCTAssertEqual(connection.peerIdentity.bundleIdentifier, testDescriptor.bundleIdentifier)
        await waitUntil { connected.value != nil }
        XCTAssertEqual(connected.value?.session, connection.session)
        XCTAssertEqual(connected.value?.hello.hostVersion, testHost.version)
        XCTAssertTrue(server.isHostConnected)

        // Commands flow one way, events the other.
        try connection.send(ExtensionCommand(ExtensionLifecycleCommand(action: .reportStatus)))
        var commands = server.commands.makeAsyncIterator()
        let command = await commands.next()
        XCTAssertEqual(try command?.decode(ExtensionLifecycleCommand.self).action, .reportStatus)
        server.updateStatus(ExtensionStatusReport(state: .active))
        var events = connection.events.makeAsyncIterator()
        let event = await events.next()
        XCTAssertEqual(connection.decode(event!, as: ExtensionStatusReport.self)?.state, .active)
        await connection.close(.hostQuit)
    }

    func testEachConnectionGetsAFreshSession() async throws {
        let server = makeServer()
        let first = try await openInMemory(to: server)
        await first.close(.hostQuit)
        await waitUntil { !server.isHostConnected }
        let second = try await openInMemory(to: server)
        XCTAssertNotEqual(first.session, second.session)
        await second.close(.hostQuit)
    }

    func testHandshakeOverARealSocket() async throws {
        let directory = try shortTemporaryDirectory()
        defer { removeDirectory(directory) }
        let server = makeServer(directory: directory)
        try server.start()
        let transport = try ExtensionSocketTransport.connect(directory: directory, socketName: testDescriptor.socketName)
        XCTAssertEqual(transport.peer.userID, geteuid())
        XCTAssertEqual(transport.peer.processID, getpid())
        XCTAssertEqual(transport.peer.auditToken?.count, 32)
        let connection = try await ExtensionHostConnection.open(transport: transport, descriptor: testDescriptor,
                                                                host: testHost, validator: trustingValidator)
        XCTAssertEqual(connection.manifest.id, testDescriptor.id)
        await connection.close(.hostQuit)
        let awaited1 = await connection.end
        XCTAssertEqual(awaited1, .goodbye(.hostQuit, fromPeer: false))
        await server.stop()
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent("t.sock").path))
    }

    func testNoAPIVersionOverlapIsRejected() async throws {
        let server = makeServer(manifest: testManifest(apiVersion: 1))
        let newer = ExtensionDescriptor(
            id: testDescriptor.id, bundleIdentifier: testDescriptor.bundleIdentifier, displayName: "Test",
            summary: "A test companion.", socketName: "t", urlScheme: "notchako-test", capabilities: [],
            permissions: [], supportedAPIVersions: 2...3, minimumVersion: ExtensionVersion(1), isExperimental: false,
            symbolName: "star")
        do {
            _ = try await openInMemory(to: server, descriptor: newer)
            XCTFail("Expected a rejection")
        } catch ExtensionError.rejected(let code, _) {
            XCTAssertEqual(code, .unsupportedAPIVersion)
        }
    }

    func testNoWireVersionOverlapIsRejected() async throws {
        let server = makeServer()
        let (hostEnd, companionEnd) = ExtensionInMemoryTransport.pair()
        server.accept(companionEnd)
        let raw = RawPeer(hostEnd)
        let hello = ExtensionHello(hostBundleIdentifier: "dev.fnsh.notchako", hostVersion: ExtensionVersion(2),
                                   wireVersions: 2...3, apiVersions: 1...1)
        try await raw.send(.hello, session: ExtensionFrame.noSession, topic: ExtensionHello.topic,
                           payload: try ExtensionJSON.encode(hello))
        let reply = try await raw.read()
        XCTAssertEqual(reply.kind, .reject)
        XCTAssertEqual(try ExtensionJSON.decode(ExtensionRejection.self, from: reply.payload).code, .unsupportedWireVersion)
    }

    func testMalformedHelloIsRejected() async throws {
        let server = makeServer()
        let (hostEnd, companionEnd) = ExtensionInMemoryTransport.pair()
        server.accept(companionEnd)
        let raw = RawPeer(hostEnd)
        try await raw.send(.hello, session: ExtensionFrame.noSession, topic: ExtensionHello.topic, payload: Data("{}".utf8))
        let reply = try await raw.read()
        XCTAssertEqual(try ExtensionJSON.decode(ExtensionRejection.self, from: reply.payload).code, .malformed)
        XCTAssertFalse(server.isHostConnected)
    }

    func testARejectionSentBeforeTheHelloIsStillReported() async throws {
        let (hostEnd, companionEnd) = ExtensionInMemoryTransport.pair()
        let rejection = ExtensionRejection(code: .busy, message: "Busy.")
        try await sendFrame(ExtensionFrame(kind: .reject, session: ExtensionFrame.noSession, sequence: 1,
                                           topic: ExtensionRejection.topic, payload: try ExtensionJSON.encode(rejection)),
                            on: companionEnd)
        companionEnd.close()
        await assertThrows(.rejected(.busy, "Busy.")) {
            try await ExtensionHostConnection.open(transport: hostEnd, descriptor: testDescriptor, host: testHost,
                                                   validator: trustingValidator)
        }
    }

    func testSecondConnectionIsBusy() async throws {
        let server = makeServer()
        let first = try await openInMemory(to: server)
        await assertThrows(.rejected(.busy, "Another Notchako is already connected.")) {
            try await openInMemory(to: server)
        }
        XCTAssertNil(first.currentEnd, "The first host keeps its connection.")
        await first.close(.hostQuit)
    }

    func testSecondConnectionIsBusyOverARealSocket() async throws {
        let directory = try shortTemporaryDirectory()
        defer { removeDirectory(directory) }
        let server = makeServer(directory: directory)
        try server.start()
        let first = try await ExtensionHostConnection.open(
            transport: try ExtensionSocketTransport.connect(directory: directory, socketName: "t"),
            descriptor: testDescriptor, host: testHost, validator: trustingValidator)
        do {
            _ = try await ExtensionHostConnection.open(
                transport: try ExtensionSocketTransport.connect(directory: directory, socketName: "t"),
                descriptor: testDescriptor, host: testHost, validator: trustingValidator)
            XCTFail("Expected busy")
        } catch ExtensionError.rejected(let code, _) {
            XCTAssertEqual(code, .busy)
        }
        await first.close(.hostQuit)
        await server.stop()
    }

    func testSilentCompanionTimesOut() async throws {
        let clock = ManualClock()
        let (hostEnd, companionEnd) = ExtensionInMemoryTransport.pair()
        let opening = Task {
            try await ExtensionHostConnection.open(transport: hostEnd, descriptor: testDescriptor, host: testHost,
                                                   validator: trustingValidator, options: ExtensionConnectionOptions(clock: clock))
        }
        await waitUntil { clock.sleeperCount == 1 }
        clock.advance(by: ExtensionRuntime.handshakeTimeout)
        await assertThrows(.timeout(.handshake)) { try await opening.value }
        _ = companionEnd
    }

    func testSilentHostTimesOutAtTheCompanion() async throws {
        let clock = ManualClock()
        let server = makeServer(options: ExtensionConnectionOptions(clock: clock))
        let (hostEnd, companionEnd) = ExtensionInMemoryTransport.pair()
        server.accept(companionEnd)
        await waitUntil { clock.sleeperCount == 1 }
        clock.advance(by: ExtensionRuntime.handshakeTimeout)
        let ended = try await hostEnd.receive(upTo: 16)
        XCTAssertTrue(ended.isEmpty, "The companion hangs up on a silent host.")
        // The slot is free again.
        await waitUntil { (try? await openInMemory(to: server)) != nil }
    }

    func testWelcomeWithTheWrongManifestIdentifier() async throws {
        let server = makeServer(manifest: testManifest(id: "dev.fnsh.other"))
        await assertThrows(.incompatible(.identifierMismatch)) { try await openInMemory(to: server) }
    }

    func testOldCompanionNeedsAnUpdate() async throws {
        let server = makeServer(manifest: testManifest(version: ExtensionVersion(0, 9, 0)))
        do {
            _ = try await openInMemory(to: server)
            XCTFail("Expected incompatible")
        } catch ExtensionError.incompatible(let reason) {
            XCTAssertEqual(ExtensionCompatibility(failing: reason), .updateRequired(.extensionVersionBelowMinimum(ExtensionVersion(1))))
        }
    }

    func testCompanionNeedingANewerHostIsIncompatible() async throws {
        let server = makeServer(manifest: testManifest(minimumHostVersion: ExtensionVersion(9)))
        do {
            _ = try await openInMemory(to: server)
            XCTFail("Expected incompatible")
        } catch ExtensionError.incompatible(let reason) {
            XCTAssertEqual(ExtensionCompatibility(failing: reason), .incompatible(.hostVersionBelowMinimum(ExtensionVersion(9))))
        }
    }

    func testUntrustedCompanionIsRefusedBeforeHello() async throws {
        let validator = ExtensionSecurityValidator(policy: .release, inspector: FakeInspector.unsignedPeers)
        let (hostEnd, companionEnd) = ExtensionInMemoryTransport.pair()
        await assertThrows(.untrusted(.unsigned)) {
            try await ExtensionHostConnection.open(transport: hostEnd, descriptor: testDescriptor, host: testHost,
                                                   validator: validator)
        }
        let received = try await companionEnd.receive(upTo: 16)
        XCTAssertTrue(received.isEmpty, "Nothing was sent to an untrusted peer.")
    }

    func testUntrustedHostIsDroppedBeforeAnythingIsRead() async throws {
        let validator = ExtensionSecurityValidator(policy: .release, inspector: FakeInspector.unsignedPeers)
        let server = makeServer(validator: validator)
        let (hostEnd, companionEnd) = ExtensionInMemoryTransport.pair()
        server.accept(companionEnd)
        let received = try await hostEnd.receive(upTo: 16)
        XCTAssertTrue(received.isEmpty)
        XCTAssertFalse(server.isHostConnected)
    }

    func testRejectionWithoutWelcomeIsReported() async throws {
        let (hostEnd, companionEnd) = ExtensionInMemoryTransport.pair()
        let raw = RawPeer(companionEnd)
        let opening = Task {
            try await ExtensionHostConnection.open(transport: hostEnd, descriptor: testDescriptor, host: testHost,
                                                   validator: trustingValidator)
        }
        _ = try await raw.read()
        try await raw.send(.event, session: UUID(), topic: "kit.status", payload: Data())
        await assertThrows(.protocolViolation("Expected a welcome.")) { try await opening.value }
    }
}
