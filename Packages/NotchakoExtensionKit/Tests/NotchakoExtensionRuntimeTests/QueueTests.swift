import Foundation
import NotchakoExtensionKit
@testable import NotchakoExtensionRuntime
import XCTest

final class QueueTests: XCTestCase {
    /// A connection whose peer reads nothing. The in-memory pair holds one
    /// byte, so the writer blocks on its first frame. Tests end these by
    /// dropping the peer: a goodbye to a peer that never reads could only
    /// finish on the goodbye timer.
    private func stalledConnection(limit: Int = ExtensionRuntime.outgoingQueueLimit,
                                   clock: any ExtensionClock = ExtensionSystemClock()) async throws
        -> (ExtensionHostConnection, RawPeer) {
        let (hostEnd, companionEnd) = ExtensionInMemoryTransport.pair(capacity: 1)
        let raw = RawPeer(companionEnd)
        async let session = raw.acceptHello()
        let connection = try await ExtensionHostConnection.open(
            transport: hostEnd, descriptor: testDescriptor, host: testHost, validator: trustingValidator,
            options: ExtensionConnectionOptions(clock: clock, outgoingQueueLimit: limit))
        _ = try await session
        try connection.send(ExtensionCommand(topic: "block"))
        await waitUntil { connection.channel.pendingOutgoingCount == 0 }
        return (connection, raw)
    }

    func testReplacementKeepsOnlyTheNewestPerTopic() async throws {
        let (connection, raw) = try await stalledConnection()
        for value in 1...5 {
            try connection.send(ExtensionCommand(topic: "levels", payload: Data("\(value)".utf8)), replaceable: true)
            try connection.send(ExtensionCommand(topic: "phase", payload: Data("p\(value)".utf8)), replaceable: true)
        }
        try connection.send(ExtensionCommand(topic: "once", payload: Data("x".utf8)))
        try connection.send(ExtensionCommand(topic: "once", payload: Data("y".utf8)))
        XCTAssertEqual(connection.queuedOutgoingCount, 4)

        var received: [String] = []
        while received.count < 5 {
            let frame = try await raw.read()
            if frame.kind == .command { received.append("\(frame.topic)=\(String(decoding: frame.payload, as: UTF8.self))") }
        }
        XCTAssertEqual(received, ["block=", "levels=5", "phase=p5", "once=x", "once=y"])
        raw.transport.close()
    }

    /// Reads command frames as "topic=payload" until `count` arrived.
    private func readCommands(_ raw: RawPeer, count: Int) async throws -> [String] {
        var received: [String] = []
        while received.count < count {
            let frame = try await raw.read()
            if frame.kind == .command { received.append("\(frame.topic)=\(String(decoding: frame.payload, as: UTF8.self))") }
        }
        return received
    }

    func testNewerReplaceableMessageDoesNotOvertakeEarlierMessages() async throws {
        let (connection, raw) = try await stalledConnection()
        try connection.send(ExtensionCommand(topic: "phase", payload: Data("A".utf8)), replaceable: true)
        try connection.send(ExtensionCommand(topic: "result", payload: Data("R".utf8)))
        try connection.send(ExtensionCommand(topic: "phase", payload: Data("B".utf8)), replaceable: true)
        XCTAssertEqual(connection.queuedOutgoingCount, 2)
        let received = try await readCommands(raw, count: 3)
        XCTAssertEqual(received, ["block=", "result=R", "phase=B"])
        raw.transport.close()
    }

    func testReplacementKeepsTheOrderOfEverythingElse() async throws {
        let (connection, raw) = try await stalledConnection()
        try connection.send(ExtensionCommand(topic: "levels", payload: Data("1".utf8)), replaceable: true)
        try connection.send(ExtensionCommand(topic: "phase", payload: Data("A".utf8)), replaceable: true)
        try connection.send(ExtensionCommand(topic: "result", payload: Data("R".utf8)))
        try connection.send(ExtensionCommand(topic: "levels", payload: Data("2".utf8)), replaceable: true)
        try connection.send(ExtensionCommand(topic: "other", payload: Data("O".utf8)))
        try connection.send(ExtensionCommand(topic: "phase", payload: Data("B".utf8)), replaceable: true)
        let received = try await readCommands(raw, count: 5)
        XCTAssertEqual(received, ["block=", "result=R", "levels=2", "other=O", "phase=B"])
        raw.transport.close()
    }

    func testReplacingInAFullQueueKeepsOrderAndDoesNotOverload() async throws {
        let (connection, raw) = try await stalledConnection(limit: 3)
        try connection.send(ExtensionCommand(topic: "phase", payload: Data("A".utf8)), replaceable: true)
        try connection.send(ExtensionCommand(topic: "r1"))
        try connection.send(ExtensionCommand(topic: "r2"))
        // Full. The newer phase frees the older one's slot and goes to the back.
        try connection.send(ExtensionCommand(topic: "phase", payload: Data("B".utf8)), replaceable: true)
        XCTAssertNil(connection.currentEnd)
        XCTAssertEqual(connection.queuedOutgoingCount, 3)
        let received = try await readCommands(raw, count: 4)
        XCTAssertEqual(received, ["block=", "r1=", "r2=", "phase=B"])
        raw.transport.close()
    }

    func testMessagesQueuedBeforeAGoodbyeArriveInOrder() async throws {
        let clock = ManualClock()
        let (connection, raw) = try await stalledConnection(clock: clock)
        try connection.send(ExtensionCommand(topic: "phase", payload: Data("A".utf8)), replaceable: true)
        try connection.send(ExtensionCommand(topic: "shutdown"))
        try connection.send(ExtensionCommand(topic: "phase", payload: Data("B".utf8)), replaceable: true)
        let closing = Task { await connection.close(.hostQuit) }
        await waitUntil { connection.channel.pendingOutgoingCount == 2 && clock.sleeperCount >= 2 }
        XCTAssertThrowsError(try connection.send(ExtensionCommand(topic: "late"), replaceable: true))
        var received: [String] = []
        while true {
            let frame = try await raw.read()
            if frame.kind == .command { received.append("\(frame.topic)=\(String(decoding: frame.payload, as: UTF8.self))") }
            if frame.kind == .goodbye { break }
        }
        XCTAssertEqual(received, ["block=", "shutdown=", "phase=B"])
        await closing.value
        let end = await connection.end
        XCTAssertEqual(end, .goodbye(.hostQuit, fromPeer: false))
    }

    func testOverflowOfIrreplaceableMessagesCloses() async throws {
        let (connection, _) = try await stalledConnection(limit: 8)
        for index in 0..<8 { try connection.send(ExtensionCommand(topic: "n\(index)")) }
        XCTAssertThrowsError(try connection.send(ExtensionCommand(topic: "overflow"))) { error in
            XCTAssertEqual(error as? ExtensionError, .overloaded)
        }
        let awaited1 = await connection.end
        XCTAssertEqual(awaited1, .lost(.overloaded))
    }

    func testFullQueueDropsTheOldestReplaceableMessage() async throws {
        let (connection, raw) = try await stalledConnection(limit: 3)
        try connection.send(ExtensionCommand(topic: "a"), replaceable: true)
        try connection.send(ExtensionCommand(topic: "b"))
        try connection.send(ExtensionCommand(topic: "c"))
        try connection.send(ExtensionCommand(topic: "d"))
        XCTAssertNil(connection.currentEnd)
        var topics: [String] = []
        while topics.count < 4 {
            let frame = try await raw.read()
            if frame.kind == .command { topics.append(frame.topic) }
        }
        XCTAssertEqual(topics, ["block", "b", "c", "d"])
        raw.transport.close()
    }

    func testSlowReaderDoesNotGrowMemory() async throws {
        let (connection, raw) = try await stalledConnection()
        for index in 0..<10_000 {
            let topic = index.isMultiple(of: 2) ? "levels" : "phase"
            try connection.send(ExtensionCommand(topic: topic, payload: Data(repeating: 1, count: 32)), replaceable: true)
            XCTAssertLessThanOrEqual(connection.queuedOutgoingCount, 2)
        }
        XCTAssertNil(connection.currentEnd)
        XCTAssertLessThanOrEqual((raw.transport as! ExtensionInMemoryTransport).bufferedInboundBytes, 1)
        raw.transport.close()
    }

    func testSlowConsumerPausesReadingInsteadOfBuffering() async throws {
        let server = makeServer()
        let connection = try await openInMemory(to: server, topics: ["test.levels"],
                                                options: ExtensionConnectionOptions(incomingQueueLimit: 4),
                                                capacity: 4 * 1024)
        // The host never reads its events. The companion keeps sending until it is told to slow down.
        var sent = 0
        while sent < 2_000, server.queuedOutgoingCount < ExtensionRuntime.outgoingQueueLimit - 1 {
            try server.send(ExtensionEvent(topic: "test.levels", payload: Data(repeating: 7, count: 100)))
            sent += 1
            if sent.isMultiple(of: 16) { try? await Task.sleep(nanoseconds: 1_000_000) }
        }
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertLessThanOrEqual(connection.events.count, 4)
        XCTAssertLessThan(sent, 2_000, "Back-pressure reached the sender.")
        XCTAssertNil(connection.currentEnd)
        await connection.close(.hostQuit)
    }

    func testBoundedStreamHandsOverInOrderAndFinishes() async {
        let stream = ExtensionMessageStream<Int>(capacity: 2)
        let producer = Task {
            for value in 0..<100 { await stream.push(value) }
            stream.finish()
        }
        var seen: [Int] = []
        for await value in stream {
            XCTAssertLessThanOrEqual(stream.count, 2)
            seen.append(value)
        }
        await producer.value
        XCTAssertEqual(seen, Array(0..<100))
        let accepted = await stream.push(1)
        XCTAssertFalse(accepted)
    }
}
