import AppKit

/// Browser Live Audio is a background app (`LSUIElement`): no Dock icon and no menu
/// bar until its settings window opens.
@main
enum BrowserLiveAudioApp {
    @MainActor
    static func main() {
        let application = NSApplication.shared
        let delegate = AppDelegate()
        application.delegate = delegate
        application.setActivationPolicy(.accessory)
        // The application keeps only a weak reference to its delegate.
        withExtendedLifetime(delegate) {
            application.run()
        }
    }
}
