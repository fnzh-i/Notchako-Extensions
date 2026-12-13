import Foundation
import NotchakoExtensionKit
@testable import NotchakoExtensionRuntime
import XCTest

final class ThroughputTests: XCTestCase {
    /// 10,000 small events over a real Unix socket, with the sender respecting
    /// the outgoing queue limit. Only a generous bound is asserted; the time is printed.
    func testTenThousandEventsOverARealSocket() async throws {
        let directory = try shortTemporaryDirectory()
        defer { removeDirectory(directory) }
        let server = makeServer(directory: directory)
        try server.start()
        let connection = try await ExtensionHostConnection.open(
            transport: try ExtensionSocketTransport.connect(directory: directory, socketName: "t"),
            descriptor: testDescriptor, host: testHost, validator: trustingValidator, acceptedEventTopics: ["test.levels"])

        let count = 10_000
        let payload = Data(#"{"bands":[12,200,90,4],"signal":true}"#.utf8)
        let started = Date()
        let sender = Task {
            for _ in 0..<count {
                while server.queuedOutgoingCount >= ExtensionRuntime.outgoingQueueLimit - 1 { await Task.yield() }
                try server.send(ExtensionEvent(topic: "test.levels", payload: payload))
            }
        }
        var received = 0
        for await event in connection.events {
            XCTAssertEqual(event.payload, payload)
            received += 1
            if received == count { break }
        }
        let elapsed = Date().timeIntervalSince(started)
        try await sender.value
        XCTAssertEqual(received, count)
        XCTAssertNil(connection.currentEnd)
        print("throughput: \(count) events in \(String(format: "%.3f", elapsed)) s")
        XCTAssertLessThan(elapsed, 20)
        await connection.close(.hostQuit)
        await server.stop()
    }
}
