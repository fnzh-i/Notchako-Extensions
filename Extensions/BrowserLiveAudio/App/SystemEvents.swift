import AppKit

/// Tells the service when the Mac sleeps, the screen locks or the user
/// switches away, so capture stops on its own (architecture section 6).
/// Nothing restarts on wake: Notchako asks again if it still wants live bars.
@MainActor
final class SystemEvents {
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []

    init(onPause: @escaping @MainActor () -> Void) {
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification,
                     NSWorkspace.sessionDidResignActiveNotification] {
            observe(workspace, name, onPause)
        }
        observe(DistributedNotificationCenter.default(), Notification.Name("com.apple.screenIsLocked"), onPause)
    }

    private func observe(_ center: NotificationCenter, _ name: Notification.Name,
                         _ action: @escaping @MainActor () -> Void) {
        let token = center.addObserver(forName: name, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { action() }
        }
        observers.append((center, token))
    }

    deinit {
        for (center, token) in observers { center.removeObserver(token) }
    }
}
