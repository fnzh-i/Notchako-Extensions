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
