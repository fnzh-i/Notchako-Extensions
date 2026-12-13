import AppKit
import NotchWhoEngine
import NotchWhoService
import SwiftUI

/// Which screen the window shows. One window, so closing it always cancels
/// whatever is running and releases the camera.
@MainActor
@Observable
final class NotchWhoWindowRoute {
    var enrolling = false
    /// Shows how to allow the camera (Notchako asked for a permission that was already answered).
    var explainsCamera = false
}

/// The settings window. While it is open NotchWho is a regular app with a Dock
/// icon and a menu bar; when it closes the app is invisible again.
@MainActor
final class SettingsWindowPresenter: NSObject, NSWindowDelegate {
    private let controller: NotchWhoController
    private let service: NotchWhoService
    private let route = NotchWhoWindowRoute()
    private var window: NSWindow?

    init(controller: NotchWhoController, service: NotchWhoService) {
        self.controller = controller
        self.service = service
    }

    func show(_ screen: NotchWhoWindowScreen) {
        switch screen {
        case .enrollment:
            route.enrolling = true
        case .cameraPermission:
            route.explainsCamera = true
        case .settings:
            // Leave an open window where it is: switching away would cancel a setup in progress.
            if window == nil { route.enrolling = false }
        }
        NSApp.setActivationPolicy(.regular)
        if let window {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate()
            return
        }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 680),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        window.title = "NotchWho"
        window.minSize = NSSize(width: 480, height: 520)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: NotchWhoWindowRoot(controller: controller, service: service, route: route))
        window.delegate = self
        self.window = window
        service.setWindowOpen(true)
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    func close() {
        window?.close()
    }

    func windowWillClose(_ notification: Notification) {
        // Closing the window ends enrollment, tests and checks, and frees the camera.
        controller.cancelEnrollment()
        controller.cancel()
        route.enrolling = false
        route.explainsCamera = false
        window?.delegate = nil
        window = nil
        NSApp.setActivationPolicy(.accessory)
        service.setWindowOpen(false)
    }
}

struct NotchWhoWindowRoot: View {
    let controller: NotchWhoController
    let service: NotchWhoService
    let route: NotchWhoWindowRoute
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if route.enrolling {
                NotchWhoEnrollmentView(controller: controller, service: service) { route.enrolling = false }
                    .transition(.opacity)
            } else {
                NotchWhoSettingsWindow(controller: controller, service: service, route: route) { route.enrolling = true }
                    .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: route.enrolling)
    }
}
