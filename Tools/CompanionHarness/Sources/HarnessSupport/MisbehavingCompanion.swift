import Foundation
import NotchakoExtensionKit
import NotchakoExtensionRuntime
import os

/// A companion that completes the handshake and then breaks the rules, to
/// check that Notchako closes the connection. It speaks frames by hand on a
/// real socket and still checks who connected before reading anything.
public final class MisbehavingCompanion: Sendable {
    public enum Fault: String, CaseIterable, Sendable {
        /// A frame whose header has the wrong magic number.
        case frame
        /// Three status reports whose bodies fail validation.
        case schema
        /// A frame of a kind only the host may send (a hello).
        case kind
    }

    public let fault: Fault
    public let manifest: ExtensionManifest
    public let socketName: String
    public let directory: URL
    public let validator: ExtensionSecurityValidator
    private let log: HarnessLog
    private let listener = OSAllocatedUnfairLock<ExtensionSocketListener?>(uncheckedState: nil)
    private let served = OSAllocatedUnfairLock(initialState: false)

    /// A trusted host has connected.
    public var hasServed: Bool { served.withLock { $0 } }

    public init(fault: Fault, manifest: ExtensionManifest, socketName: String, directory: URL,
                validator: ExtensionSecurityValidator, log: HarnessLog) {
        self.fault = fault
        self.manifest = manifest
        self.socketName = socketName
        self.directory = directory
        self.validator = validator
        self.log = log
    }

    /// Listens and serves the first trusted host, then calls `finished` once
    /// that host has closed the connection.
    public func start(finished: @escaping @Sendable (_ hostClosed: Bool) -> Void) throws {
        let listener = try ExtensionSocketListener(directory: directory, socketName: socketName)
        self.listener.withLock { $0 = listener }
        let served = served
        listener.start { [self] transport in
            guard (try? validator.validateHost(transport.peer)) != nil else {
                log.emit("untrusted-peer", "pid=\(transport.peer.processID)")
                transport.close()
                return
            }
            let first = served.withLock { taken -> Bool in
                defer { taken = true }
                return !taken
            }
            guard first else { transport.close(); return }
            Task {
                let closed = await self.serve(transport)
                finished(closed)
            }
        }
    }

    public func stop() {
        listener.withLock { $0 }?.close()
    }

    /// True when the host closed the connection after the fault.
    private func serve(_ transport: any ExtensionTransport) async -> Bool {
        let peer = RawFrames(transport)
        do {
            let hello = try await peer.read()
            guard hello.kind == .hello else {
                log.emit("bad-peer-error", "reason=expected-hello")
                transport.close()
                return false
            }
            let session = UUID()
            let welcome = ExtensionWelcome(session: session, wireVersion: ExtensionWire.version, manifest: manifest,
                                           status: ExtensionStatusReport(state: .ready))
            try await peer.send(.welcome, session: session, topic: ExtensionWelcome.topic,
                                payload: try ExtensionJSON.encode(welcome))
            log.emit("host-connected", "session=\(session.uuidString)")
            switch fault {
            case .frame:
                var bytes = try peer.encode(.event, session: session, topic: ExtensionStatusReport.topic,
                                            payload: try ExtensionJSON.encode(ExtensionStatusReport(state: .ready)))
                // The magic number follows the 4-byte length.
                bytes[bytes.startIndex + 4] = 0xFF
                bytes[bytes.startIndex + 5] = 0xFF
                try await transport.send(bytes)
            case .schema:
                for _ in 0..<ExtensionRuntime.violationLimit {
                    try await peer.send(.event, session: session, topic: ExtensionStatusReport.topic,
                                        payload: Data(#"{"state":"ready","permissions":{},"detail":"not a token!"}"#.utf8))
                }
            case .kind:
                try await peer.send(.hello, session: session, topic: ExtensionHello.topic, payload: hello.payload)
            }
            log.emit("fault-sent", "fault=\(fault.rawValue)")
        } catch {
            log.emit("bad-peer-error", "reason=\((error as? ExtensionError)?.code ?? "io")")
            transport.close()
            return false
        }
        // Everything Notchako still sends is read and dropped until it hangs up.
        while (try? await peer.read()) != nil {}
        log.emit("host-closed")
        transport.close()
        return true
    }
}

/// Reads and writes whole frames on a transport.
final class RawFrames: @unchecked Sendable {
    private let transport: any ExtensionTransport
    private var buffer = Data()
    private var sequence: UInt64 = 0

    init(_ transport: any ExtensionTransport) { self.transport = transport }

    func read() async throws -> ExtensionFrame {
        while true {
            if let frame = try ExtensionFrameCodec.decode(from: &buffer) { return frame }
            let chunk = try await transport.receive(upTo: ExtensionRuntime.readChunkBytes)
            guard !chunk.isEmpty else { throw ExtensionError.disconnected }
            buffer.append(chunk)
        }
    }

    func encode(_ kind: ExtensionFrame.Kind, session: UUID, topic: String, payload: Data) throws -> Data {
        sequence += 1
        return try ExtensionFrameCodec.encode(ExtensionFrame(kind: kind, session: session, sequence: sequence,
                                                             topic: topic, payload: payload))
    }

    func send(_ kind: ExtensionFrame.Kind, session: UUID, topic: String, payload: Data) async throws {
        try await transport.send(try encode(kind, session: session, topic: topic, payload: payload))
    }
}
