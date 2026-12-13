import Foundation

/// Constants of the wire format.
public enum ExtensionWire {
    /// Version written into every frame.
    public static let version = 1
    public static let supportedVersions: ClosedRange<Int> = 1...1
    /// "NK": lets a reader reject a peer that is not speaking this protocol at all.
    public static let magic: UInt16 = 0x4E4B
    /// Hard cap on one frame (header, topic and body), excluding the length prefix.
    public static let maximumFrameBytes = 262_144
    public static let maximumTopicBytes = 96
    public static let lengthPrefixBytes = 4
    /// magic 2 + version 1 + kind 1 + sequence 8 + session 16 + topic length 2.
    public static let headerBytes = 30
}

/// One message on the wire.
///
///     u32  length of everything after this field (headerBytes…maximumFrameBytes)
///     u16  magic 0x4E4B
///     u8   wire version
///     u8   kind
///     u64  sequence        strictly increasing per sender, starting at 1
///     16B  session         all zero until the welcome assigns one
///     u16  topic length
///     …    topic           ASCII letters, digits, ".", "-", "_"
///     …    payload         JSON (may be empty)
///
/// All integers are big-endian.
public struct ExtensionFrame: Equatable, Sendable {
    public enum Kind: UInt8, Sendable, CaseIterable {
        case hello = 1, welcome = 2, reject = 3, command = 4, event = 5, ping = 6, pong = 7, goodbye = 8
    }

    /// The all-zero session carried by frames sent before the welcome.
    public static let noSession = UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0))

    public var kind: Kind
    public var session: UUID
    public var sequence: UInt64
    public var topic: String
    public var payload: Data

    public init(kind: Kind, session: UUID, sequence: UInt64, topic: String = "", payload: Data = Data()) {
        self.kind = kind
        self.session = session
        self.sequence = sequence
        self.topic = topic
        self.payload = payload
    }
}

/// Encodes and decodes frames. Pure and allocation-light; it never touches a socket.
public enum ExtensionFrameCodec {
    /// Returns the frame with its length prefix, ready to write.
    public static func encode(_ frame: ExtensionFrame) throws -> Data {
        let topic = Array(frame.topic.utf8)
        guard topic.count <= ExtensionWire.maximumTopicBytes, topic.allSatisfy(isTopicByte) else {
            throw ExtensionError.protocolViolation("The topic is not valid.")
        }
        let length = ExtensionWire.headerBytes + topic.count + frame.payload.count
        guard length <= ExtensionWire.maximumFrameBytes else { throw ExtensionError.payloadTooLarge(length) }

        var data = Data(capacity: ExtensionWire.lengthPrefixBytes + length)
        append(UInt32(length), to: &data)
        append(ExtensionWire.magic, to: &data)
        data.append(UInt8(ExtensionWire.version))
        data.append(frame.kind.rawValue)
        append(frame.sequence, to: &data)
        withUnsafeBytes(of: frame.session.uuid) { data.append(contentsOf: $0) }
        append(UInt16(topic.count), to: &data)
        data.append(contentsOf: topic)
        data.append(frame.payload)
        return data
    }

    /// Decodes one frame from the start of `bytes`.
    ///
    /// Returns `nil` when more bytes are needed. Throws for anything malformed
    /// or over the limit; after a throw the stream cannot be resynchronised and
    /// the caller must close the connection.
    public static func decode(_ bytes: UnsafeRawBufferPointer) throws -> (frame: ExtensionFrame, consumed: Int)? {
        let prefix = ExtensionWire.lengthPrefixBytes
        guard bytes.count >= prefix else { return nil }
        let length = Int(UInt32(bigEndian: bytes.loadUnaligned(fromByteOffset: 0, as: UInt32.self)))
        guard length >= ExtensionWire.headerBytes else {
            throw ExtensionError.protocolViolation("A frame is shorter than its header.")
        }
        guard length <= ExtensionWire.maximumFrameBytes else { throw ExtensionError.payloadTooLarge(length) }
        guard bytes.count >= prefix + length else { return nil }

        let magic = UInt16(bigEndian: bytes.loadUnaligned(fromByteOffset: prefix, as: UInt16.self))
        guard magic == ExtensionWire.magic else { throw ExtensionError.protocolViolation("Not a Notchako extension frame.") }
        let version = Int(bytes[prefix + 2])
        guard ExtensionWire.supportedVersions.contains(version) else {
            throw ExtensionError.protocolViolation("Unsupported wire version \(version).")
        }
        guard let kind = ExtensionFrame.Kind(rawValue: bytes[prefix + 3]) else {
            throw ExtensionError.protocolViolation("Unknown frame kind.")
        }
        let sequence = UInt64(bigEndian: bytes.loadUnaligned(fromByteOffset: prefix + 4, as: UInt64.self))
        var uuid = ExtensionFrame.noSession.uuid
        withUnsafeMutableBytes(of: &uuid) { target in
            target.copyMemory(from: UnsafeRawBufferPointer(rebasing: bytes[(prefix + 12)..<(prefix + 28)]))
        }
        let topicLength = Int(UInt16(bigEndian: bytes.loadUnaligned(fromByteOffset: prefix + 28, as: UInt16.self)))
        guard topicLength <= ExtensionWire.maximumTopicBytes,
              ExtensionWire.headerBytes + topicLength <= length else {
            throw ExtensionError.protocolViolation("The topic length is not valid.")
        }
        let topicStart = prefix + ExtensionWire.headerBytes
        let topicBytes = bytes[topicStart..<(topicStart + topicLength)]
        guard topicBytes.allSatisfy(isTopicByte) else { throw ExtensionError.protocolViolation("The topic is not valid.") }
        let topic = String(decoding: topicBytes, as: UTF8.self)
        let payloadStart = topicStart + topicLength
        let payload = Data(bytes[payloadStart..<(prefix + length)])
        let frame = ExtensionFrame(kind: kind, session: UUID(uuid: uuid), sequence: sequence, topic: topic, payload: payload)
        return (frame, prefix + length)
    }

    /// Convenience over `decode(_:)`: removes the decoded frame from the front of `buffer`.
    public static func decode(from buffer: inout Data) throws -> ExtensionFrame? {
        let result = try buffer.withUnsafeBytes { try decode($0) }
        guard let result else { return nil }
        buffer.removeSubrange(buffer.startIndex..<(buffer.startIndex + result.consumed))
        return result.frame
    }

    @inline(__always)
    private static func isTopicByte(_ byte: UInt8) -> Bool {
        ExtensionText.isAlphanumeric(byte) || byte == 0x2E || byte == 0x2D || byte == 0x5F
    }

    private static func append<T: FixedWidthInteger>(_ value: T, to data: inout Data) {
        withUnsafeBytes(of: value.bigEndian) { data.append(contentsOf: $0) }
    }
}
