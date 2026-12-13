import AppKit
import BrowserLiveAudioService
import Observation
import SwiftUI

/// Asks the open window to bring a section into view.
@MainActor
@Observable
final class WindowFocusRequest {
    private(set) var focus: LiveAudioService.WindowFocus = .general
    /// Changes on every request, so asking twice for the same section still scrolls.
    private(set) var count = 0

    func request(_ focus: LiveAudioService.WindowFocus) {
        self.focus = focus
        count += 1
    }
}

/// The one settings window. While it is open the app is a regular app with a
/// Dock icon and a small menu bar; when it closes the app is invisible again.
@MainActor
final class SettingsWindowController: NSObject, NSWindowDelegate {
    private let service: LiveAudioService
    private let focusRequest = WindowFocusRequest()
    private var window: NSWindow?

    init(service: LiveAudioService) {
        self.service = service
    }

    func show(_ focus: LiveAudioService.WindowFocus) {
        let window = self.window ?? makeWindow()
        self.window = window
        NSApp.setActivationPolicy(.regular)
        NSApp.mainMenu = MainMenu.make()
        service.setWindowOpen(true)
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
        focusRequest.request(focus)
    }

    private func makeWindow() -> NSWindow {
        let content = NSHostingController(rootView: SettingsView(service: service, focusRequest: focusRequest))
        let window = NSWindow(contentViewController: content)
        window.title = "Browser Live Audio"
        window.styleMask = [.titled, .closable, .miniaturizable]
        window.isReleasedWhenClosed = false
        // Nothing to bring back after a restart, and nothing left behind on removal.
        window.isRestorable = false
        window.setContentSize(NSSize(width: 520, height: 640))
        window.center()
        window.delegate = self
        return window
    }

    func windowWillClose(_ notification: Notification) {
        window = nil
        NSApp.mainMenu = nil
        NSApp.setActivationPolicy(.accessory)
        service.setWindowOpen(false)
    }
}
