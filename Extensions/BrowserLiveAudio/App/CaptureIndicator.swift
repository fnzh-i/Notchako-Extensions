import AppKit

/// The menu bar item that exists only while the audio tap runs, so the user
/// can always see that the Mac's sound is being listened to.
@MainActor
final class CaptureIndicator: NSObject {
    private let item: NSStatusItem
    private let openSettings: () -> Void
    private let quit: () -> Void

    init(openSettings: @escaping () -> Void, quit: @escaping () -> Void) {
        self.openSettings = openSettings
        self.quit = quit
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        super.init()

        let image = NSImage(systemSymbolName: "waveform", accessibilityDescription: "Browser Live Audio is listening")
        image?.isTemplate = true
        item.button?.image = image
        item.button?.toolTip = "Browser Live Audio is listening for Notchako's bars"

        let menu = NSMenu()
        menu.autoenablesItems = false
        let listening = NSMenuItem(title: "Listening to your Mac's sound for Notchako's bars", action: nil, keyEquivalent: "")
        listening.isEnabled = false
        menu.addItem(listening)
        let kept = NSMenuItem(title: "Nothing is recorded or saved", action: nil, keyEquivalent: "")
        kept.isEnabled = false
        menu.addItem(kept)
        menu.addItem(.separator())
        let settings = NSMenuItem(title: "Settings…", action: #selector(showSettings), keyEquivalent: ",")
        settings.target = self
        menu.addItem(settings)
        let quitItem = NSMenuItem(title: "Quit Browser Live Audio", action: #selector(quitApp), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)
        item.menu = menu
    }

    func remove() {
        NSStatusBar.system.removeStatusItem(item)
    }

    @objc private func showSettings() { openSettings() }
    @objc private func quitApp() { quit() }
}
