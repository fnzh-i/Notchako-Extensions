import AppKit

/// NotchWho is an agent app (`LSUIElement`): no Dock icon and no menu bar until
/// its window opens.
@main
enum NotchWhoMain {
    static func main() {
        MainActor.assumeIsolated {
            let app = NSApplication.shared
            let delegate = AppDelegate()
            app.delegate = delegate
            app.setActivationPolicy(.accessory)
            // The application only keeps a weak reference to its delegate.
            withExtendedLifetime(delegate) { app.run() }
        }
    }
}
