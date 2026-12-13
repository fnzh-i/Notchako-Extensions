import AppKit
import Foundation

/// Cancels an active NotchWho session when the Mac sleeps, the screens sleep or lock, the
/// user session is switched away, memory runs low, the Mac overheats, or the app quits.
/// Observers exist only between `install` and `remove`: an idle or disabled NotchWho
/// has no monitors at all.
///
/// Verify-on-wake is deliberately not implemented here: macOS has no public way to tell
/// whether a woken session is still behind the lock screen, and NotchWho must never act
/// on, or appear to answer, the lock screen.
@MainActor
final class SessionCoordinator {
    enum Reason: Equatable, Sendable { case sleep, screensSlept, screenLocked, sessionResigned, memoryPressure, thermal, terminating }

    private let workspaceCenter: NotificationCenter
    private let appCenter: NotificationCenter
    /// `com.apple.screenIsLocked` is only posted on the distributed center.
    private let lockCenter: NotificationCenter
    private let thermalState: @Sendable () -> ProcessInfo.ThermalState
    private let watchesMemory: Bool
    private var tokens: [(NotificationCenter, NSObjectProtocol)] = []
    private var memoryPressure: DispatchSourceMemoryPressure?
    private var onCancel: ((Reason) -> Void)?

    init(workspaceCenter: NotificationCenter = NSWorkspace.shared.notificationCenter,
         appCenter: NotificationCenter = .default,
         lockCenter: NotificationCenter = DistributedNotificationCenter.default(),
         thermalState: @escaping @Sendable () -> ProcessInfo.ThermalState = { ProcessInfo.processInfo.thermalState },
         watchesMemory: Bool = true) {
        self.workspaceCenter = workspaceCenter
        self.appCenter = appCenter
        self.lockCenter = lockCenter
        self.thermalState = thermalState
        self.watchesMemory = watchesMemory
    }

    deinit {
        for (center, token) in tokens { center.removeObserver(token) }
        memoryPressure?.cancel()
    }

    var isInstalled: Bool { onCancel != nil }

    /// Returns false (and installs nothing) when a session must not start at all.
    @discardableResult
    func install(onCancel: @escaping (Reason) -> Void) -> Bool {
        remove()
        guard thermalState() != .critical else { return false }
        self.onCancel = onCancel
        let workspace: [(Notification.Name, Reason)] = [
            (NSWorkspace.willSleepNotification, .sleep),
            (NSWorkspace.screensDidSleepNotification, .screensSlept),
            (NSWorkspace.sessionDidResignActiveNotification, .sessionResigned),
        ]
        for (name, reason) in workspace { observe(workspaceCenter, name, reason) }
        observe(lockCenter, Self.screenLocked, .screenLocked)
        observe(appCenter, NSApplication.willTerminateNotification, .terminating)
        observe(appCenter, ProcessInfo.thermalStateDidChangeNotification, .thermal) { [thermalState] in
            thermalState() == .critical
        }
        if watchesMemory {
            let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
            source.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.fire(.memoryPressure) } }
            memoryPressure = source
            source.resume()
        }
        return true
    }

    static let screenLocked = Notification.Name("com.apple.screenIsLocked")

    func remove() {
        for (center, token) in tokens { center.removeObserver(token) }
        tokens.removeAll()
        memoryPressure?.cancel()
        memoryPressure = nil
        onCancel = nil
    }

    private func observe(_ center: NotificationCenter, _ name: Notification.Name, _ reason: Reason,
                         when condition: @escaping @Sendable () -> Bool = { true }) {
        // Thermal notifications arrive on arbitrary threads; hop to main before acting.
        let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            guard condition() else { return }
            MainActor.assumeIsolated { self?.fire(reason) }
        }
        tokens.append((center, token))
    }

    private func fire(_ reason: Reason) {
        guard let onCancel else { return }
        remove()   // one cancellation per session
        onCancel(reason)
    }
}
