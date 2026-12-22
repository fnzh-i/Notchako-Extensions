import AppKit
import NotchWhoEngine
import NotchWhoService
import NotchakoExtensionRuntime

/// Launch modes (architecture section 9):
/// - started by Notchako (`notchako-notchwho://background` or `--background`): no window;
/// - asked for its settings (`notchako-notchwho://settings` or `--settings`): the window;
/// - opened by the user, or reopened while running: the window.
///
/// A launch URL can arrive before or after `applicationDidFinishLaunching`, so
/// the first decision waits for it when macOS says the launch was for a URL.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NotchWhoServiceDelegate {
    private let controller = NotchWhoController()
    private lazy var service = NotchWhoService(engine: controller)
    private lazy var presenter = SettingsWindowPresenter(controller: controller, service: service)

    private var didFinishLaunching = false
    /// A request that arrived by URL before launch finished.
    private var pendingRequest: NotchWhoLaunchRequest?
    private lazy var termination = CompanionTerminationCoordinator(
        prepare: { [weak self] reason in
            guard let self else { return }
            self.presenter.close()
            await self.service.stop(reason: reason)
        },
        terminate: { NSApp.terminate(nil) },
        reply: { NSApp.reply(toApplicationShouldTerminate: true) })

    func applicationWillFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = MainMenu.make()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        didFinishLaunching = true
        service.delegate = self
        // Listening starts at launch, whatever the mode.
        service.start()

        let fromArguments = NotchWhoLaunchRequest(arguments: ProcessInfo.processInfo.arguments)
        let isDefaultLaunch = notification.userInfo?[NSApplication.launchIsDefaultUserInfoKey] as? Bool ?? true
        if let pendingRequest {
            self.pendingRequest = nil
            apply(pendingRequest)
        } else if fromArguments != .user {
            apply(fromArguments)
        } else if isDefaultLaunch {
            apply(.user)
        }
        // Otherwise macOS launched NotchWho to open a URL that has not arrived yet:
        // stay windowless until it does.
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            guard let request = NotchWhoLaunchRequest(url: url) else { continue }
            if didFinishLaunching {
                apply(request)
            } else if pendingRequest == nil || request.showsWindow {
                // A settings request wins over a background one that came with it.
                pendingRequest = request
            }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        presenter.show(.settings)
        return false
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        // The camera permission may have changed in System Settings meanwhile.
        service.refreshStatus()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        // The service decides: Notchako may still be connected, or a session running.
        false
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        termination.applicationShouldTerminate() ? .terminateNow : .terminateLater
    }

    private func apply(_ request: NotchWhoLaunchRequest) {
        switch request {
        case .background: break
        case .settings, .user: presenter.show(.settings)
        }
    }

    // MARK: - NotchWhoServiceDelegate

    func notchWhoService(_ service: NotchWhoService, show screen: NotchWhoWindowScreen) {
        presenter.show(screen)
    }

    func notchWhoServiceShouldQuit(_ service: NotchWhoService) {
        termination.requestQuit(reason: .idle)
    }

    func notchWhoService(_ service: NotchWhoService, couldNotListen problem: NotchWhoListenProblem) {
        // The socket is the single-instance lock: the copy that holds it stays.
        if problem == .anotherCopyRunning { termination.requestQuit(reason: .idle) }
        // Any other problem leaves the window usable on its own; it explains what is missing.
    }
}
