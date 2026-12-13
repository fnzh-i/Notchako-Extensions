import Foundation
import NotchakoExtensionKit
import os

/// How a connection ended. Every connection ends exactly once.
public enum ExtensionConnectionEnd: Equatable, Sendable {
    /// A goodbye was exchanged. `fromPeer` is false when this side closed.
    case goodbye(ExtensionGoodbye.Reason, fromPeer: Bool)
    /// The connection dropped, timed out or was closed for a fault.
    case lost(ExtensionError)

    public var error: ExtensionError? {
        if case .lost(let error) = self { return error }
        return nil
    }
}

/// Time limits and queue sizes of one connection. The defaults are the
/// shared `ExtensionRuntime` values; tests shorten them or swap the clock.
public struct ExtensionConnectionOptions: Sendable {
    public var clock: any ExtensionClock
    public var handshakeTimeout: TimeInterval
    public var keepaliveInterval: TimeInterval
    public var keepaliveTimeout: TimeInterval
    public var goodbyeTimeout: TimeInterval
    public var outgoingQueueLimit: Int
    public var incomingQueueLimit: Int

    public init(clock: any ExtensionClock = ExtensionSystemClock(),
                handshakeTimeout: TimeInterval = ExtensionRuntime.handshakeTimeout,
                keepaliveInterval: TimeInterval = ExtensionRuntime.keepaliveInterval,
                keepaliveTimeout: TimeInterval = ExtensionRuntime.keepaliveTimeout,
                goodbyeTimeout: TimeInterval = ExtensionRuntime.goodbyeTimeout,
                outgoingQueueLimit: Int = ExtensionRuntime.outgoingQueueLimit,
                incomingQueueLimit: Int = ExtensionRuntime.incomingQueueLimit) {
        self.clock = clock
        self.handshakeTimeout = handshakeTimeout
        self.keepaliveInterval = keepaliveInterval
        self.keepaliveTimeout = keepaliveTimeout
        self.goodbyeTimeout = goodbyeTimeout
        self.outgoingQueueLimit = max(1, outgoingQueueLimit)
        self.incomingQueueLimit = max(1, incomingQueueLimit)
    }
}

/// Pulls whole frames out of a transport. Holds at most one frame's worth of
/// bytes: it never asks for more than the largest frame could still need, and
/// a length prefix over the limit fails before any of the body is read.
struct ExtensionFrameReader {
    private var buffer = Data()
    private var offset = 0
    private static let capacity = ExtensionWire.lengthPrefixBytes + ExtensionWire.maximumFrameBytes

    /// Unread bytes held right now.
    var bufferedBytes: Int { buffer.count - offset }

    mutating func next(from transport: any ExtensionTransport) async throws -> ExtensionFrame {
        while true {
            if let frame = try decodeBuffered() { return frame }
            if offset > 0 {
                buffer.removeSubrange(0..<offset)
                offset = 0
            }
            let room = Self.capacity - buffer.count
            let chunk = try await transport.receive(upTo: min(ExtensionRuntime.readChunkBytes, room))
            guard !chunk.isEmpty else { throw ExtensionError.disconnected }
            buffer.append(chunk)
        }
    }

    private mutating func decodeBuffered() throws -> ExtensionFrame? {
        guard offset < buffer.count else {
            buffer.removeAll(keepingCapacity: true)
            offset = 0
            return nil
        }
        let start = offset
        let result: (frame: ExtensionFrame, consumed: Int)?
        do {
            result = try buffer.withUnsafeBytes { raw in
                try ExtensionFrameCodec.decode(UnsafeRawBufferPointer(rebasing: raw[start...]))
            }
        } catch ExtensionError.payloadTooLarge(let length) {
            throw ExtensionError.protocolViolation("A frame of \(length) bytes is over the limit.")
        }
        guard let result else { return nil }
        offset += result.consumed
        return result.frame
    }
}

/// True for topics the frame format accepts.
func isValidTopic(_ topic: String) -> Bool {
    let bytes = topic.utf8
    return bytes.count <= ExtensionWire.maximumTopicBytes && bytes.allSatisfy { byte in
        (byte >= 0x30 && byte <= 0x39) || (byte >= 0x41 && byte <= 0x5A) || (byte >= 0x61 && byte <= 0x7A)
            || byte == 0x2E || byte == 0x2D || byte == 0x5F
    }
}

/// Writes one handshake frame directly to a transport.
func sendFrame(_ frame: ExtensionFrame, on transport: any ExtensionTransport) async throws {
    try await transport.send(try ExtensionFrameCodec.encode(frame))
}

/// One established connection, after the handshake: the bounded outgoing
/// queue, the frame checks, keepalive and the single terminal outcome.
final class ExtensionChannel<Inbound: Sendable>: @unchecked Sendable {
    enum Role {
        /// This side is the host: it receives events.
        case host
        /// This side is the companion: it receives commands.
        case companion

        var outgoingKind: ExtensionFrame.Kind { self == .host ? .command : .event }
        var incomingKind: ExtensionFrame.Kind { self == .host ? .event : .command }
    }

    private struct Outgoing {
        var topic: String
        var payload: Data
        var replaceable: Bool
    }

    private enum WriterItem {
        case frame(ExtensionFrame.Kind, String, Data)
        case goodbye(ExtensionGoodbye.Reason)
    }

    private enum EnqueueResult { case queued(CheckedContinuation<Void, Never>?), closed, overloaded }
    private enum KeepaliveStep { case fine, ping(CheckedContinuation<Void, Never>?), lost, ended }

    private struct State {
        var lastSent: UInt64
        var lastReceived: UInt64
        var lastHeard: TimeInterval
        var queue: [Outgoing] = []
        var pongDue = false
        var pingDue = false
        var goodbye: ExtensionGoodbye.Reason?
        var writerWaiting: CheckedContinuation<Void, Never>?
        var end: ExtensionConnectionEnd?
        var endWaiters: [CheckedContinuation<ExtensionConnectionEnd, Never>] = []
        var schemaFailures = 0
        var tasks: [Task<Void, Never>] = []

        var writerHasWork: Bool { pongDue || pingDue || !queue.isEmpty || goodbye != nil }
    }

    let transport: any ExtensionTransport
    let role: Role
    let session: UUID
    let options: ExtensionConnectionOptions
    let acceptedTopics: Set<String>
    let inbound: ExtensionMessageStream<Inbound>
    private let finishesInbound: Bool
    private let makeInbound: @Sendable (String, Data) -> Inbound
    private let onEnd: @Sendable (ExtensionConnectionEnd) -> Void
    private let state: OSAllocatedUnfairLock<State>

    init(transport: any ExtensionTransport, role: Role, session: UUID, lastSent: UInt64, lastReceived: UInt64,
         acceptedTopics: Set<String>, options: ExtensionConnectionOptions,
         inbound: ExtensionMessageStream<Inbound>, finishesInbound: Bool,
         makeInbound: @escaping @Sendable (String, Data) -> Inbound,
         onEnd: @escaping @Sendable (ExtensionConnectionEnd) -> Void) {
        self.transport = transport
        self.role = role
        self.session = session
        self.options = options
        self.acceptedTopics = acceptedTopics
        self.inbound = inbound
        self.finishesInbound = finishesInbound
        self.makeInbound = makeInbound
        self.onEnd = onEnd
        state = OSAllocatedUnfairLock(uncheckedState: State(lastSent: lastSent, lastReceived: lastReceived,
                                                            lastHeard: options.clock.now))
    }

    /// Starts reading (continuing from `reader`, which may already hold
    /// frames that arrived with the handshake), writing and keepalive.
    func start(reader: ExtensionFrameReader) {
        let readerTask = Task { [self] in await readLoop(reader) }
        let writerTask = Task { [self] in await writeLoop() }
        let keepaliveTask = Task { [self] in await keepaliveLoop() }
        let alreadyEnded = state.withLock { state -> Bool in
            state.tasks = [readerTask, writerTask, keepaliveTask]
            return state.end != nil
        }
        if alreadyEnded { [readerTask, writerTask, keepaliveTask].forEach { $0.cancel() } }
    }

    // MARK: Outcome

    var currentEnd: ExtensionConnectionEnd? { state.withLock { $0.end } }

    var end: ExtensionConnectionEnd {
        get async {
            await withCheckedContinuation { (continuation: CheckedContinuation<ExtensionConnectionEnd, Never>) in
                let end = state.withLock { state -> ExtensionConnectionEnd? in
                    if let end = state.end { return end }
                    state.endWaiters.append(continuation)
                    return nil
                }
                if let end { continuation.resume(returning: end) }
            }
        }
    }

    /// Records the outcome (first one wins) and tears everything down.
    func finish(_ outcome: ExtensionConnectionEnd) {
        let taken = state.withLock { state -> (CheckedContinuation<Void, Never>?, [CheckedContinuation<ExtensionConnectionEnd, Never>], [Task<Void, Never>])? in
            guard state.end == nil else { return nil }
            state.end = outcome
            state.queue.removeAll()
            defer { state.writerWaiting = nil; state.endWaiters = []; state.tasks = [] }
            return (state.writerWaiting, state.endWaiters, state.tasks)
        }
        guard let (writer, waiters, tasks) = taken else { return }
        transport.close()
        if finishesInbound { inbound.finish() }
        writer?.resume()
        tasks.forEach { $0.cancel() }
        waiters.forEach { $0.resume(returning: outcome) }
        onEnd(outcome)
    }

    // MARK: Sending

    /// Queues a command or event without waiting. A replaceable message drops
    /// an unsent one with the same topic and joins the back of the queue, so
    /// it never overtakes anything queued after the one it replaces. When the
    /// queue is full the oldest replaceable message is dropped; if there is
    /// none the connection closes as overloaded.
    func enqueue(topic: String, payload: Data, replaceable: Bool) throws {
        guard isValidTopic(topic) else { throw ExtensionError.protocolViolation("The topic is not valid.") }
        let length = ExtensionWire.headerBytes + topic.utf8.count + payload.count
        guard length <= ExtensionWire.maximumFrameBytes else { throw ExtensionError.payloadTooLarge(length) }

        let result: EnqueueResult = state.withLock { state in
            guard state.end == nil, state.goodbye == nil else { return .closed }
            let message = Outgoing(topic: topic, payload: payload, replaceable: replaceable)
            // At most one unsent replaceable message per topic is ever queued.
            if replaceable, let index = state.queue.firstIndex(where: { $0.replaceable && $0.topic == topic }) {
                state.queue.remove(at: index)
            }
            if state.queue.count >= options.outgoingQueueLimit {
                guard let oldest = state.queue.firstIndex(where: \.replaceable) else { return .overloaded }
                state.queue.remove(at: oldest)
            }
            state.queue.append(message)
            defer { state.writerWaiting = nil }
            return .queued(state.writerWaiting)
        }
        switch result {
        case .queued(let writer): writer?.resume()
        case .closed: throw ExtensionError.disconnected
        case .overloaded:
            finish(.lost(.overloaded))
            throw ExtensionError.overloaded
        }
    }

    /// Messages queued and not written yet.
    var pendingOutgoingCount: Int { state.withLock { $0.queue.count } }

    /// Sends what is queued, then a goodbye, then closes. Gives up waiting
    /// after `goodbyeTimeout`.
    func close(_ reason: ExtensionGoodbye.Reason) async {
        let writer = state.withLock { state -> CheckedContinuation<Void, Never>?? in
            guard state.end == nil else { return nil }
            if state.goodbye == nil { state.goodbye = reason }
            defer { state.writerWaiting = nil }
            return .some(state.writerWaiting)
        }
        guard let writer else { return }
        writer?.resume()
        let clock = options.clock
        let timer = Task { [self] in
            do { try await clock.sleep(for: options.goodbyeTimeout) } catch { return }
            finish(.goodbye(reason, fromPeer: false))
        }
        _ = await end
        timer.cancel()
    }

    // MARK: Schema failures

    /// A consumer found a message on a known topic that did not validate.
    /// `ExtensionRuntime.violationLimit` of them close the connection.
    func reportSchemaFailure() {
        let tooMany = state.withLock { state -> Bool in
            state.schemaFailures += 1
            return state.schemaFailures >= ExtensionRuntime.violationLimit
        }
        if tooMany { finish(.lost(.protocolViolation("Too many messages failed validation."))) }
    }

    var schemaFailureCount: Int { state.withLock { $0.schemaFailures } }

    // MARK: Loops

    private func readLoop(_ start: ExtensionFrameReader) async {
        var reader = start
        do {
            while true {
                let frame = try await reader.next(from: transport)
                if let violation = check(frame) {
                    finish(.lost(.protocolViolation(violation)))
                    return
                }
                switch frame.kind {
                case .ping:
                    let writer = state.withLock { state in
                        state.pongDue = true
                        defer { state.writerWaiting = nil }
                        return state.writerWaiting
                    }
                    writer?.resume()
                case .goodbye:
                    let reason = (try? ExtensionJSON.decode(ExtensionGoodbye.self, from: frame.payload))?.reason ?? .other
                    finish(.goodbye(reason, fromPeer: true))
                    return
                case role.incomingKind:
                    // Unknown topics are ignored so a newer peer keeps working.
                    guard acceptedTopics.contains(frame.topic) else { continue }
                    guard await inbound.push(makeInbound(frame.topic, frame.payload)) else { return }
                    if currentEnd != nil { return }
                default:
                    break
                }
            }
        } catch let error as ExtensionError {
            finish(.lost(error))
        } catch {
            finish(.lost(.disconnected))
        }
    }

    /// Session, sequence and direction checks. Returns why the frame is not acceptable.
    private func check(_ frame: ExtensionFrame) -> String? {
        let allowed: Set<ExtensionFrame.Kind> = [role.incomingKind, .ping, .pong, .goodbye]
        let now = options.clock.now
        return state.withLock { state in
            guard frame.session == session else { return "A frame carried another session." }
            guard frame.sequence > state.lastReceived else { return "A frame's sequence did not increase." }
            guard allowed.contains(frame.kind) else { return "A \(frame.kind) frame is not allowed in this direction." }
            state.lastReceived = frame.sequence
            state.lastHeard = now
            return nil
        }
    }

    private func writeLoop() async {
        while let item = await nextWriterItem() {
            let kind: ExtensionFrame.Kind
            let topic: String
            let payload: Data
            switch item {
            case .frame(let frameKind, let frameTopic, let framePayload):
                (kind, topic, payload) = (frameKind, frameTopic, framePayload)
            case .goodbye(let reason):
                kind = .goodbye
                topic = ExtensionGoodbye.topic
                payload = (try? ExtensionJSON.encode(ExtensionGoodbye(reason: reason))) ?? Data()
            }
            let sequence = state.withLock { state -> UInt64 in
                state.lastSent += 1
                return state.lastSent
            }
            do {
                let frame = ExtensionFrame(kind: kind, session: session, sequence: sequence, topic: topic, payload: payload)
                try await sendFrame(frame, on: transport)
            } catch {
                finish(.lost(.disconnected))
                return
            }
            if case .goodbye(let reason) = item {
                finish(.goodbye(reason, fromPeer: false))
                return
            }
        }
    }

    /// The next thing to write: a pong first, then a ping, then queued
    /// messages in order, and the goodbye last. `nil` once the connection ended.
    private func nextWriterItem() async -> WriterItem? {
        while true {
            let item: WriterItem?? = state.withLock { state in
                if state.end != nil { return .some(nil) }
                if state.pongDue { state.pongDue = false; return .frame(.pong, "", Data()) }
                if state.pingDue { state.pingDue = false; return .frame(.ping, "", Data()) }
                if !state.queue.isEmpty {
                    let message = state.queue.removeFirst()
                    return .frame(role.outgoingKind, message.topic, message.payload)
                }
                if let reason = state.goodbye { return .goodbye(reason) }
                return nil
            }
            if let item { return item }
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                let resumeNow = state.withLock { state -> Bool in
                    if state.end != nil || state.writerHasWork { return true }
                    state.writerWaiting = continuation
                    return false
                }
                if resumeNow { continuation.resume() }
            }
        }
    }

    /// Runs only while connected. A quiet peer gets a ping; a peer that stays
    /// silent past `keepaliveTimeout` is lost.
    private func keepaliveLoop() async {
        let clock = options.clock
        while true {
            do { try await clock.sleep(for: options.keepaliveInterval) } catch { return }
            let now = clock.now
            let step: KeepaliveStep = state.withLock { state in
                if state.end != nil { return .ended }
                let quiet = now - state.lastHeard
                if quiet >= options.keepaliveTimeout { return .lost }
                guard quiet >= options.keepaliveInterval else { return .fine }
                state.pingDue = true
                defer { state.writerWaiting = nil }
                return .ping(state.writerWaiting)
            }
            switch step {
            case .fine: continue
            case .ping(let writer): writer?.resume()
            case .lost:
                finish(.lost(.timeout(.response)))
                return
            case .ended: return
            }
        }
    }
}
