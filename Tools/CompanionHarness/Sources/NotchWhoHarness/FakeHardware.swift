import Foundation
import NotchakoExtensionKit
import NotchakoExtensionRuntime
import NotchWhoService
import os

/// Camera access as a fixed answer. Asking for it plays a user who agrees, so
/// macOS is never asked anything.
public final class FixedCameraAuthorization: CameraAuthorizing {
    private let state: OSAllocatedUnfairLock<ExtensionPermissionStatus>
    private let onRequest: @Sendable () -> Void

    public init(_ status: ExtensionPermissionStatus, onRequest: @escaping @Sendable () -> Void = {}) {
        state = OSAllocatedUnfairLock(initialState: status)
        self.onRequest = onRequest
    }

    public func status() -> ExtensionPermissionStatus { state.withLock { $0 } }

    public func requestAccess() async -> Bool {
        onRequest()
        return state.withLock { status in
            if status == .notDetermined { status = .granted }
            return status == .granted
        }
    }
}

/// The system clock, except that the service's idle quit delay is replaced by
/// a shorter one so checks do not wait 20 seconds for each quit.
///
/// `NotchWhoService` has no setting for that delay, so the wait is recognised
/// by its length. Its other waits (renewal, result hold) have other lengths
/// and pass through unchanged.
public struct IdleDelayClock: ExtensionClock {
    public let idleDelay: TimeInterval
    /// The service's own delay (`NotchWhoService.idleQuitDelay`).
    public let serviceDelay: TimeInterval
    private let system = ExtensionSystemClock()

    public init(idleDelay: TimeInterval, serviceDelay: TimeInterval) {
        self.idleDelay = idleDelay
        self.serviceDelay = serviceDelay
    }

    public var now: TimeInterval { system.now }

    public func sleep(for seconds: TimeInterval) async throws {
        try await system.sleep(for: adjusted(seconds))
    }

    func adjusted(_ seconds: TimeInterval) -> TimeInterval {
        abs(seconds - serviceDelay) < 0.000_1 ? idleDelay : seconds
    }
}
