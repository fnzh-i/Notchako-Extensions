import Darwin
import Foundation
import NotchakoExtensionKit
import os

/// Who is on the other end of a transport, as the kernel reports it.
public struct ExtensionPeerCredentials: Equatable, Sendable {
    public var userID: uid_t
    public var processID: pid_t
    /// The peer's 32-byte audit token (`LOCAL_PEERTOKEN`). `nil` when the
    /// transport cannot name its peer, which no release policy accepts.
    public var auditToken: Data?

    public init(userID: uid_t, processID: pid_t, auditToken: Data?) {
        self.userID = userID
        self.processID = processID
        self.auditToken = auditToken
    }

    /// This process, without an audit token. Used by the in-memory transport.
    public static var currentProcess: ExtensionPeerCredentials {
        ExtensionPeerCredentials(userID: geteuid(), processID: getpid(), auditToken: nil)
    }
}

/// An ordered, reliable byte stream between the host and one companion.
///
/// One task may wait in `receive` and one in `send` at the same time; the
/// connection code never does more. `close` may be called from anywhere, any
/// number of times, and makes every pending and later call finish.
public protocol ExtensionTransport: AnyObject, Sendable {
    /// Read once when the transport is created; never changes.
    var peer: ExtensionPeerCredentials { get }

    /// Writes all of `data`. Suspends while the peer is not reading; never
    /// blocks a thread. Throws `ExtensionError.disconnected` once closed.
    func send(_ data: Data) async throws

    /// Returns between 1 and `maximumBytes` bytes, or empty data when the peer
    /// closed its end. Throws `ExtensionError.disconnected` once closed locally.
    func receive(upTo maximumBytes: Int) async throws -> Data

    func close()
}

// MARK: - In memory

/// Two connected endpoints in one process, for tests. Each direction buffers at
/// most `capacity` bytes; a writer waits until the reader makes room, like a
/// socket would.
public final class ExtensionInMemoryTransport: ExtensionTransport, @unchecked Sendable {
    public let peer: ExtensionPeerCredentials
    private let inbound: Pipe
    private let outbound: Pipe

    /// `first.peer` is `secondIdentity` and the other way round, so each end
    /// sees who the other one claims to be.
    public static func pair(capacity: Int = 64 * 1024,
                            firstIdentity: ExtensionPeerCredentials = .currentProcess,
                            secondIdentity: ExtensionPeerCredentials = .currentProcess)
        -> (ExtensionInMemoryTransport, ExtensionInMemoryTransport) {
        let a = Pipe(capacity: capacity)
        let b = Pipe(capacity: capacity)
        return (ExtensionInMemoryTransport(peer: secondIdentity, inbound: a, outbound: b),
                ExtensionInMemoryTransport(peer: firstIdentity, inbound: b, outbound: a))
    }

    private init(peer: ExtensionPeerCredentials, inbound: Pipe, outbound: Pipe) {
        self.peer = peer
        self.inbound = inbound
        self.outbound = outbound
    }

    public func send(_ data: Data) async throws {
        var offset = data.startIndex
        while offset < data.endIndex {
            offset = try await outbound.write(data, from: offset)
        }
    }

    public func receive(upTo maximumBytes: Int) async throws -> Data {
        try await inbound.read(upTo: max(1, maximumBytes))
    }

    public func close() {
        inbound.close(reader: true)
        outbound.close(reader: false)
    }

    /// Bytes written by the other end and not read yet.
    var bufferedInboundBytes: Int { inbound.count }

    /// One direction of the pair.
    private final class Pipe: @unchecked Sendable {
        private struct State {
            var bytes = Data()
            /// The reading end closed its side: writes fail, reads fail.
            var readerClosed = false
            /// The writing end closed its side: reads drain then see end of stream.
            var writerClosed = false
            var waitingReader: CheckedContinuation<Void, Never>?
            var waitingWriter: CheckedContinuation<Void, Never>?
        }

        private let capacity: Int
        private let state = OSAllocatedUnfairLock(uncheckedState: State())

        init(capacity: Int) { self.capacity = max(1, capacity) }

        var count: Int { state.withLock { $0.bytes.count } }

        /// Writes what fits and returns the new offset; waits when full.
        func write(_ data: Data, from offset: Data.Index) async throws -> Data.Index {
            while true {
                enum Step { case wrote(Data.Index, CheckedContinuation<Void, Never>?), full, closed }
                let step: Step = state.withLock { state in
                    if state.readerClosed || state.writerClosed { return .closed }
                    let room = capacity - state.bytes.count
                    guard room > 0 else { return .full }
                    let end = min(data.endIndex, offset + room)
                    state.bytes.append(data[offset..<end])
                    let reader = state.waitingReader
                    state.waitingReader = nil
                    return .wrote(end, reader)
                }
                switch step {
                case .closed:
                    throw ExtensionError.disconnected
                case .wrote(let end, let reader):
                    reader?.resume()
                    return end
                case .full:
                    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                        let resumeNow = state.withLock { state -> Bool in
                            if state.readerClosed || state.writerClosed || state.bytes.count < capacity { return true }
                            state.waitingWriter = continuation
                            return false
                        }
                        if resumeNow { continuation.resume() }
                    }
                }
            }
        }

        func read(upTo maximumBytes: Int) async throws -> Data {
            while true {
                enum Step { case data(Data, CheckedContinuation<Void, Never>?), end, closed, empty }
                let step: Step = state.withLock { state in
                    if state.readerClosed { return .closed }
                    if !state.bytes.isEmpty {
                        let take = min(maximumBytes, state.bytes.count)
                        let chunk = Data(state.bytes.prefix(take))
                        state.bytes.removeFirst(take)
                        let writer = state.waitingWriter
                        state.waitingWriter = nil
                        return .data(chunk, writer)
                    }
                    return state.writerClosed ? .end : .empty
                }
                switch step {
                case .closed: throw ExtensionError.disconnected
                case .end: return Data()
                case .data(let chunk, let writer):
                    writer?.resume()
                    return chunk
                case .empty:
                    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                        let resumeNow = state.withLock { state -> Bool in
                            if state.readerClosed || state.writerClosed || !state.bytes.isEmpty { return true }
                            state.waitingReader = continuation
                            return false
                        }
                        if resumeNow { continuation.resume() }
                    }
                }
            }
        }

        func close(reader: Bool) {
            let waiters = state.withLock { state -> [CheckedContinuation<Void, Never>] in
                if reader { state.readerClosed = true; state.bytes = Data() } else { state.writerClosed = true }
                let waiters = [state.waitingReader, state.waitingWriter].compactMap { $0 }
                state.waitingReader = nil
                state.waitingWriter = nil
                return waiters
            }
            waiters.forEach { $0.resume() }
        }
    }
}
