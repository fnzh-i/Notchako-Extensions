import Foundation
import os

/// A bounded, single-consumer async sequence of incoming messages.
///
/// When the consumer falls behind and `capacity` messages are waiting, the
/// producer (the connection's reader) waits too, so reading from the peer
/// pauses and memory stays flat. Iterate it from one task only.
public final class ExtensionMessageStream<Element: Sendable>: AsyncSequence, Sendable {
    private struct State {
        var buffer: [Element] = []
        var finished = false
        var consumer: CheckedContinuation<Element?, Never>?
        var producer: CheckedContinuation<Void, Never>?
    }

    private enum PushStep { case done(Bool), handOff(CheckedContinuation<Element?, Never>), wait }
    private enum TakeStep { case value(Element?, CheckedContinuation<Void, Never>?), wait }

    public let capacity: Int
    private let state = OSAllocatedUnfairLock(initialState: State())

    init(capacity: Int = ExtensionRuntime.incomingQueueLimit) {
        self.capacity = Swift.max(1, capacity)
    }

    /// Messages waiting for the consumer.
    public var count: Int { state.withLock { $0.buffer.count } }

    /// Adds one message, waiting while the buffer is full. Returns false once
    /// the stream has finished.
    @discardableResult
    func push(_ element: Element) async -> Bool {
        while true {
            let step: PushStep = state.withLock { state in
                if state.finished { return .done(false) }
                if let consumer = state.consumer {
                    state.consumer = nil
                    return .handOff(consumer)
                }
                if state.buffer.count < capacity {
                    state.buffer.append(element)
                    return .done(true)
                }
                return .wait
            }
            switch step {
            case .done(let accepted):
                return accepted
            case .handOff(let consumer):
                consumer.resume(returning: element)
                return true
            case .wait:
                await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                    let resumeNow = state.withLock { state -> Bool in
                        if state.finished || state.buffer.count < capacity { return true }
                        state.producer = continuation
                        return false
                    }
                    if resumeNow { continuation.resume() }
                }
            }
        }
    }

    /// Ends the sequence once the buffered messages are consumed.
    func finish() {
        let (consumer, producer) = state.withLock { state in
            state.finished = true
            defer { state.consumer = nil; state.producer = nil }
            return (state.consumer, state.producer)
        }
        consumer?.resume(returning: nil)
        producer?.resume()
    }

    /// Drops what is waiting, for example messages from a host that is gone.
    func discardBuffered() {
        let producer = state.withLock { state in
            state.buffer.removeAll()
            defer { state.producer = nil }
            return state.producer
        }
        producer?.resume()
    }

    private func next() async -> Element? {
        let step: TakeStep = state.withLock { state in
            if !state.buffer.isEmpty {
                let element = state.buffer.removeFirst()
                defer { state.producer = nil }
                return .value(element, state.producer)
            }
            return state.finished ? .value(nil, nil) : .wait
        }
        switch step {
        case .value(let element, let producer):
            producer?.resume()
            return element
        case .wait:
            return await withTaskCancellationHandler {
                await withCheckedContinuation { (continuation: CheckedContinuation<Element?, Never>) in
                    let outcome: TakeStep = state.withLock { state in
                        if !state.buffer.isEmpty {
                            let element = state.buffer.removeFirst()
                            defer { state.producer = nil }
                            return .value(element, state.producer)
                        }
                        if state.finished || Task.isCancelled { return .value(nil, nil) }
                        state.consumer = continuation
                        return .wait
                    }
                    if case .value(let element, let producer) = outcome {
                        producer?.resume()
                        continuation.resume(returning: element)
                    }
                }
            } onCancel: {
                let consumer = state.withLock { state in
                    defer { state.consumer = nil }
                    return state.consumer
                }
                consumer?.resume(returning: nil)
            }
        }
    }

    public struct AsyncIterator: AsyncIteratorProtocol {
        let stream: ExtensionMessageStream<Element>
        public mutating func next() async -> Element? { await stream.next() }
    }

    public func makeAsyncIterator() -> AsyncIterator { AsyncIterator(stream: self) }
}
