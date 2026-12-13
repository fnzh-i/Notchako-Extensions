import Foundation
import os

/// Monotonic time and sleeping, injected so tests never wait for real.
public protocol ExtensionClock: Sendable {
    /// Seconds since an arbitrary fixed point. Never goes backwards.
    var now: TimeInterval { get }
    /// Suspends for `seconds`. Throws `CancellationError` when the task is cancelled.
    func sleep(for seconds: TimeInterval) async throws
}

/// The real clock (`ContinuousClock`, which keeps counting while the Mac sleeps).
public struct ExtensionSystemClock: ExtensionClock {
    private let clock = ContinuousClock()
    private let origin: ContinuousClock.Instant

    public init() { origin = clock.now }

    public var now: TimeInterval {
        let elapsed = origin.duration(to: clock.now).components
        return TimeInterval(elapsed.seconds) + TimeInterval(elapsed.attoseconds) / 1e18
    }

    public func sleep(for seconds: TimeInterval) async throws {
        // An explicit tolerance: without one the system may coalesce the wake-up
        // by many seconds in a background process, which turned a one-second
        // goodbye wait into tens of seconds.
        let duration = Duration.seconds(max(0, seconds))
        try await clock.sleep(until: clock.now.advanced(by: duration), tolerance: max(.milliseconds(5), duration / 20))
    }
}

extension ExtensionClock where Self == ExtensionSystemClock {
    public static var system: ExtensionSystemClock { ExtensionSystemClock() }
}

/// Runs `body` and gives up after `seconds` on `clock`. When the deadline
/// passes, `onTimeout` runs (it should make `body` return, for example by
/// closing the transport it waits on) and `timeoutError` is thrown.
func withDeadline<T: Sendable>(_ seconds: TimeInterval, clock: any ExtensionClock, timeoutError: Error,
                               onTimeout: @escaping @Sendable () -> Void,
                               _ body: () async throws -> T) async throws -> T {
    let fired = OSAllocatedUnfairLock(initialState: false)
    let timer = Task {
        do { try await clock.sleep(for: seconds) } catch { return }
        fired.withLock { $0 = true }
        onTimeout()
    }
    defer { timer.cancel() }
    do {
        let value = try await body()
        if fired.withLock({ $0 }) { throw timeoutError }
        return value
    } catch {
        throw fired.withLock({ $0 }) ? timeoutError : error
    }
}
