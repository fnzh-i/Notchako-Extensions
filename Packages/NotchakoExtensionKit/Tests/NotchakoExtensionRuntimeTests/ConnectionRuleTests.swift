import Foundation
import NotchakoExtensionKit
@testable import NotchakoExtensionRuntime
import XCTest

/// Frame rules enforced after the handshake.
final class ConnectionRuleTests: XCTestCase {
    private func assertLostForViolation(_ connection: ExtensionHostConnection,
                                        file: StaticString = #filePath, line: UInt = #line) async {
        let end = await connection.end
        guard case .lost(.protocolViolation) = end else {
            return XCTFail("Expected a protocol violation, got \(end)", file: file, line: line)
        }
    }

    func testWrongSessionCloses() async throws {
        let (connection, raw, _) = try await openAgainstRawCompanion()
        try await raw.send(.event, session: UUID(), topic: "test.levels")
        await assertLostForViolation(connection)
    }

    func testZeroSessionAfterWelcomeCloses() async throws {
        let (connection, raw, _) = try await openAgainstRawCompanion()
        try await raw.send(.event, session: ExtensionFrame.noSession, topic: "test.levels")
        await assertLostForViolation(connection)
    }

    func testRepeatedSequenceCloses() async throws {
        let (connection, raw, session) = try await openAgainstRawCompanion()
        try await raw.send(.event, session: session, sequence: 5, topic: "test.levels")
        try await raw.send(.event, session: session, sequence: 5, topic: "test.levels")
        await assertLostForViolation(connection)
    }

    func testLowerSequenceCloses() async throws {
        let (connection, raw, session) = try await openAgainstRawCompanion()
        try await raw.send(.event, session: session, sequence: 9, topic: "test.levels")
        try await raw.send(.event, session: session, sequence: 3, topic: "test.levels")
        await assertLostForViolation(connection)
    }

    func testSequenceOfTheWelcomeCannotBeReused() async throws {
        let (connection, raw, session) = try await openAgainstRawCompanion()
        try await raw.send(.event, session: session, sequence: 1, topic: "test.levels")
        await assertLostForViolation(connection)
    }

    func testCommandFromTheCompanionCloses() async throws {
        let (connection, raw, session) = try await openAgainstRawCompanion()
        try await raw.send(.command, session: session, topic: "test.levels")
        await assertLostForViolation(connection)
    }

    func testSecondWelcomeCloses() async throws {
        let (connection, raw, session) = try await openAgainstRawCompanion()
        try await raw.send(.welcome, session: session, topic: ExtensionWelcome.topic)
        await assertLostForViolation(connection)
    }

    func testEventFromTheHostClosesAtTheCompanion() async throws {
        let gone = Box<ExtensionConnectionEnd?>(nil)
        let server = makeServer(onHostGone: { gone.value = $0 })
        let (hostEnd, companionEnd) = ExtensionInMemoryTransport.pair()
        server.accept(companionEnd)
        let raw = RawPeer(hostEnd)
        let hello = ExtensionHello(hostBundleIdentifier: "dev.fnsh.notchako", hostVersion: ExtensionVersion(2), apiVersions: 1...1)
        try await raw.send(.hello, session: ExtensionFrame.noSession, topic: ExtensionHello.topic,
                           payload: try ExtensionJSON.encode(hello))
        let welcome = try await raw.read()
        try await raw.send(.event, session: welcome.session, topic: "test.command")
        await waitUntil { gone.value != nil }
        guard case .lost(.protocolViolation) = gone.value else { return XCTFail("\(String(describing: gone.value))") }
        XCTAssertFalse(server.isHostConnected)
    }

    func testOversizeLengthPrefixClosesBeforeTheBody() async throws {
        let (connection, raw, _) = try await openAgainstRawCompanion()
        try await raw.transport.send(Data([0x7F, 0xFF, 0xFF, 0xFF]))
        await assertLostForViolation(connection)
        // Nothing past the prefix was needed to decide.
        XCTAssertNotNil(connection.currentEnd)
    }

    func testUndersizeLengthPrefixCloses() async throws {
        let (connection, raw, _) = try await openAgainstRawCompanion()
        try await raw.transport.send(Data([0, 0, 0, 3, 1, 2, 3]))
        await assertLostForViolation(connection)
    }

    func testThreeSchemaFailuresClose() async throws {
        let (connection, raw, session) = try await openAgainstRawCompanion()
        for _ in 0..<ExtensionRuntime.violationLimit {
            try await raw.send(.event, session: session, topic: ExtensionStatusReport.topic, payload: Data("{\"state\":1}".utf8))
        }
        var events = connection.events.makeAsyncIterator()
        for index in 0..<ExtensionRuntime.violationLimit {
            guard let event = await events.next() else { break }
            XCTAssertNil(connection.decode(event, as: ExtensionStatusReport.self))
            if index < ExtensionRuntime.violationLimit - 1 { XCTAssertNil(connection.currentEnd) }
        }
        await assertLostForViolation(connection)
    }

    func testTwoSchemaFailuresAreTolerated() async throws {
        let (connection, raw, session) = try await openAgainstRawCompanion()
        connection.reportSchemaFailure()
        connection.reportSchemaFailure()
        try await raw.send(.event, session: session, topic: "test.levels", payload: Data("{}".utf8))
        var events = connection.events.makeAsyncIterator()
        let event = await events.next()
        XCTAssertEqual(event?.topic, "test.levels")
        XCTAssertNil(connection.currentEnd)
        await connection.close(.hostQuit)
    }

    func testUnknownTopicIsIgnored() async throws {
        let (connection, raw, session) = try await openAgainstRawCompanion()
        try await raw.send(.event, session: session, topic: "from.the.future", payload: Data("{}".utf8))
        let status = try ExtensionEvent(ExtensionStatusReport(state: .active))
        try await raw.send(.event, session: session, topic: status.topic, payload: status.payload)
        var events = connection.events.makeAsyncIterator()
        let event = await events.next()
        XCTAssertEqual(event, status)
        XCTAssertNil(connection.currentEnd)
        XCTAssertEqual(connection.channel.schemaFailureCount, 0)
        await connection.close(.hostQuit)
    }

    func testSendingAnInvalidTopicOrHugePayloadThrowsAndKeepsTheConnection() async throws {
        let (connection, _, _) = try await openAgainstRawCompanion()
        XCTAssertThrowsError(try connection.send(ExtensionCommand(topic: "bad topic")))
        XCTAssertThrowsError(try connection.send(ExtensionCommand(topic: "x", payload: Data(count: ExtensionWire.maximumFrameBytes))))
        XCTAssertNil(connection.currentEnd)
    }
}

/// How connections end.
final class DisconnectTests: XCTestCase {
    func testPeerClosingWithoutGoodbyeIsLost() async throws {
        let (connection, raw, _) = try await openAgainstRawCompanion()
        raw.transport.close()
        let awaited1 = await connection.end
        XCTAssertEqual(awaited1, .lost(.disconnected))
    }

    func testGoodbyeCarriesItsReason() async throws {
        let (connection, raw, session) = try await openAgainstRawCompanion()
        try await raw.send(.goodbye, session: session, topic: ExtensionGoodbye.topic,
                           payload: try ExtensionJSON.encode(ExtensionGoodbye(reason: .idle)))
        let awaited2 = await connection.end
        XCTAssertEqual(awaited2, .goodbye(.idle, fromPeer: true))
        // Later sends fail instead of disappearing.
        XCTAssertThrowsError(try connection.send(ExtensionCommand(topic: "kit.lifecycle")))
    }

    func testHostGoodbyeReachesTheCompanion() async throws {
        let gone = Box<ExtensionConnectionEnd?>(nil)
        let server = makeServer(onHostGone: { gone.value = $0 })
        let connection = try await openInMemory(to: server)
        try connection.send(ExtensionCommand(ExtensionLifecycleCommand(action: .shutdown)))
        await connection.close(.disabled)
        await waitUntil { gone.value != nil }
        XCTAssertEqual(gone.value, .goodbye(.disabled, fromPeer: true))
        // The shutdown command went out before the goodbye and is still delivered.
        var commands = server.commands.makeAsyncIterator()
        let command = await commands.next()
        XCTAssertEqual(try command?.decode(ExtensionLifecycleCommand.self).action, .shutdown)
        let awaited3 = await connection.end
        XCTAssertEqual(awaited3, .goodbye(.disabled, fromPeer: false))
    }

    func testCompanionStopSaysGoodbye() async throws {
        let server = makeServer()
        let connection = try await openInMemory(to: server)
        await server.stop(.idle)
        let awaited4 = await connection.end
        XCTAssertEqual(awaited4, .goodbye(.idle, fromPeer: true))
    }

    func testKilledListenerIsNoticedByTheClient() async throws {
        let directory = try shortTemporaryDirectory()
        defer { removeDirectory(directory) }
        // A companion that dies without a goodbye: its listener and its end of the connection just vanish.
        let listener = try ExtensionSocketListener(directory: directory, socketName: "t")
        let accepted = Box<ExtensionSocketTransport?>(nil)
        listener.start { accepted.value = $0 }
        let hostEnd = try ExtensionSocketTransport.connect(directory: directory, socketName: "t")
        await waitUntil { accepted.value != nil }
        let raw = RawPeer(accepted.value!)
        async let session = raw.acceptHello()
        let connection = try await ExtensionHostConnection.open(transport: hostEnd, descriptor: testDescriptor,
                                                                host: testHost, validator: trustingValidator)
        _ = try await session
        listener.close()
        accepted.value?.close()
        let awaited5 = await connection.end
        XCTAssertEqual(awaited5, .lost(.disconnected))
        XCTAssertThrowsError(try ExtensionSocketTransport.connect(directory: directory, socketName: "t")) { error in
            XCTAssertEqual(error as? ExtensionSocketError, .nothingListening)
        }
    }

    func testPeerThatStopsAnsweringIsLost() async throws {
        let clock = ManualClock()
        let (connection, raw, _) = try await openAgainstRawCompanion(options: ExtensionConnectionOptions(clock: clock))
        await waitUntil { clock.sleeperCount == 1 }
        clock.advance(by: ExtensionRuntime.keepaliveInterval)
        // A quiet peer gets a ping first.
        let ping = try await raw.read()
        XCTAssertEqual(ping.kind, .ping)
        let lost = await advance(clock, step: ExtensionRuntime.keepaliveInterval) { connection.currentEnd != nil }
        XCTAssertTrue(lost)
        XCTAssertEqual(connection.currentEnd, .lost(.timeout(.response)))
        XCTAssertEqual(clock.sleeperCount, 0, "No timer is left once the connection is gone.")
    }

    func testPeerThatAnswersPingsStays() async throws {
        let clock = ManualClock()
        let (connection, raw, session) = try await openAgainstRawCompanion(options: ExtensionConnectionOptions(clock: clock))
        for _ in 0..<6 {
            await waitUntil { clock.sleeperCount == 1 }
            clock.advance(by: ExtensionRuntime.keepaliveInterval)
            let ping = try await raw.read()
            XCTAssertEqual(ping.kind, .ping)
            try await raw.send(.pong, session: session)
            await waitUntil { connection.channel.pendingOutgoingCount == 0 }
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTAssertNil(connection.currentEnd)
        await connection.close(.hostQuit)
    }

    func testPingIsAnsweredWithPong() async throws {
        let (connection, raw, session) = try await openAgainstRawCompanion()
        try await raw.send(.ping, session: session)
        let pong = try await raw.read()
        XCTAssertEqual(pong.kind, .pong)
        XCTAssertEqual(pong.session, session)
        XCTAssertEqual(pong.sequence, 2, "The hello was 1.")
        await connection.close(.hostQuit)
    }
}
