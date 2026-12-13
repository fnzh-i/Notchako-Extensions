import Foundation
@testable import NotchakoExtensionKit
import XCTest

/// Deterministic, so a failure can be reproduced.
private struct SplitMix64: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

final class FrameCodecFuzzTests: XCTestCase {
    /// Decodes everything it can from `bytes`; checks nothing is read past the end.
    private func drain(_ bytes: [UInt8]) {
        var offset = 0
        while offset < bytes.count {
            let result: (frame: ExtensionFrame, consumed: Int)?
            do {
                result = try bytes.withUnsafeBytes { raw in
                    try ExtensionFrameCodec.decode(UnsafeRawBufferPointer(rebasing: raw[offset...]))
                }
            } catch {
                XCTAssertTrue(error is ExtensionError)
                return
            }
            guard let (frame, consumed) = result else { return }
            XCTAssertGreaterThanOrEqual(consumed, ExtensionWire.lengthPrefixBytes + ExtensionWire.headerBytes)
            XCTAssertLessThanOrEqual(offset + consumed, bytes.count)
            XCTAssertLessThanOrEqual(frame.topic.utf8.count, ExtensionWire.maximumTopicBytes)
            offset += consumed
        }
    }

    func testRandomByteStreamsNeverCrash() {
        var random = SplitMix64(state: 1)
        for _ in 0..<5_000 {
            let length = Int.random(in: 0...300, using: &random)
            var bytes = (0..<length).map { _ in UInt8.random(in: 0...255, using: &random) }
            // Half the time give it a plausible length prefix so decoding goes deeper.
            if bytes.count >= 6, Bool.random(using: &random) {
                let body = UInt32(bytes.count - 4)
                bytes[0] = UInt8(body >> 24); bytes[1] = UInt8((body >> 16) & 0xFF)
                bytes[2] = UInt8((body >> 8) & 0xFF); bytes[3] = UInt8(body & 0xFF)
                bytes[4] = 0x4E; bytes[5] = 0x4B
            }
            drain(bytes)
        }
    }

    func testRandomMutationsOfValidFramesNeverCrash() throws {
        var random = SplitMix64(state: 2)
        let kinds = ExtensionFrame.Kind.allCases
        for _ in 0..<5_000 {
            let topic = String(repeating: "a.b-c_", count: Int.random(in: 0...16, using: &random))
            let payload = Data((0..<Int.random(in: 0...64, using: &random)).map { _ in UInt8.random(in: 0...255, using: &random) })
            let frame = ExtensionFrame(kind: kinds.randomElement(using: &random)!, session: UUID(),
                                       sequence: UInt64.random(in: 1...UInt64.max, using: &random), topic: topic, payload: payload)
            var bytes = [UInt8](try ExtensionFrameCodec.encode(frame) + ExtensionFrameCodec.encode(frame))
            for _ in 0..<Int.random(in: 1...4, using: &random) {
                let index = Int.random(in: 0..<bytes.count, using: &random)
                bytes[index] = UInt8.random(in: 0...255, using: &random)
            }
            if Bool.random(using: &random) { bytes.removeLast(Int.random(in: 0..<bytes.count, using: &random)) }
            drain(bytes)
        }
    }

    func testEveryPrefixOfAValidFrameAsksForMore() throws {
        let bytes = [UInt8](try ExtensionFrameCodec.encode(ExtensionFrame(kind: .event, session: UUID(), sequence: 3,
                                                                          topic: "audio.levels", payload: Data("{}".utf8))))
        for end in 0..<bytes.count {
            let result = try Array(bytes[0..<end]).withUnsafeBytes { try ExtensionFrameCodec.decode($0) }
            XCTAssertNil(result, "prefix \(end)")
        }
    }

    private func frameBytes(topic: String = "a.b", payload: Data = Data()) throws -> [UInt8] {
        [UInt8](try ExtensionFrameCodec.encode(ExtensionFrame(kind: .event, session: UUID(), sequence: 1, topic: topic, payload: payload)))
    }

    private func assertRejected(_ bytes: [UInt8], _ expected: ExtensionError? = nil, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try bytes.withUnsafeBytes { try ExtensionFrameCodec.decode($0) }, file: file, line: line) { error in
            if let expected { XCTAssertEqual(error as? ExtensionError, expected, file: file, line: line) }
        }
    }

    func testEveryDocumentedRejection() throws {
        let valid = try frameBytes()
        // Length below the header.
        assertRejected([0, 0, 0, 29] + [UInt8](repeating: 0, count: 29),
                       .protocolViolation("A frame is shorter than its header."))
        // Length over 256 KiB, decided from the prefix alone.
        assertRejected([0, 4, 0, 1], .payloadTooLarge(262_145))
        // Bad magic.
        var bytes = valid; bytes[5] = 0x00
        assertRejected(bytes, .protocolViolation("Not a Notchako extension frame."))
        // Unsupported wire version.
        bytes = valid; bytes[6] = 2
        assertRejected(bytes, .protocolViolation("Unsupported wire version 2."))
        // Unknown kinds.
        for kind: UInt8 in [0, 9, 255] {
            bytes = valid; bytes[7] = kind
            assertRejected(bytes, .protocolViolation("Unknown frame kind."))
        }
        // Topic longer than 96 bytes, and a topic length past the end of the frame.
        bytes = valid; bytes[32] = 0; bytes[33] = 97
        assertRejected(bytes, .protocolViolation("The topic length is not valid."))
        bytes = valid; bytes[33] = 4
        assertRejected(bytes, .protocolViolation("The topic length is not valid."))
        // Topic characters outside letters, digits, ".", "-", "_".
        for bad: UInt8 in [0x20, 0x2F, 0x00, 0xC3] {
            bytes = valid; bytes[34] = bad
            assertRejected(bytes, .protocolViolation("The topic is not valid."))
        }
        // Encoding refuses the same things.
        XCTAssertThrowsError(try frameBytes(topic: String(repeating: "x", count: 97)))
        XCTAssertThrowsError(try frameBytes(topic: "é"))
        XCTAssertThrowsError(try frameBytes(payload: Data(count: ExtensionWire.maximumFrameBytes - 30 - 2)))
    }

    func testTheLargestFrameIsAccepted() throws {
        let payload = Data(count: ExtensionWire.maximumFrameBytes - ExtensionWire.headerBytes - 3)
        let bytes = try frameBytes(payload: payload)
        XCTAssertEqual(bytes.count, ExtensionWire.lengthPrefixBytes + ExtensionWire.maximumFrameBytes)
        let result = try bytes.withUnsafeBytes { try ExtensionFrameCodec.decode($0) }
        XCTAssertEqual(result?.frame.payload.count, payload.count)
    }
}
