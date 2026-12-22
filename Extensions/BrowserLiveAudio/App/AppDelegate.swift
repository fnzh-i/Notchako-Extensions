import AppKit
import BrowserLiveAudioService
import NotchakoExtensionRuntime
import os

/// Starts the service, decides whether to show the window (architecture
/// section 9), and does what only the app can do for the service.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, LiveAudioServiceDelegate {
    private let service = LiveAudioService.standard()
    private lazy var settingsWindow = SettingsWindowController(service: service)
    private var indicator: CaptureIndicator?
    private var systemEvents: SystemEvents?
    private var signalSources: [DispatchSourceSignal] = []
    private let log = Logger(subsystem: "dev.fnsh.notchako.audio", category: "app")

    private var finishedLaunching = false
    /// A URL that arrived before launching finished.
    private var pendingRequest: LaunchRequest?
    private lazy var termination = CompanionTerminationCoordinator(
        prepare: { [weak self] reason in
            guard let self else { return }
            self.indicator?.remove()
            self.indicator = nil
            await self.service.prepareToQuit(reason: reason)
        },
        terminate: { NSApp.terminate(nil) },
        reply: { NSApp.reply(toApplicationShouldTerminate: true) })

    // MARK: Launch

    func applicationDidFinishLaunching(_ notification: Notification) {
        service.delegate = self
        systemEvents = SystemEvents { [weak self] in self?.service.systemWillSleep() }
        installSignalHandlers()
        // Listening starts at launch, whichever way the app was started.
        service.start()

        finishedLaunching = true
        // A second copy found the first one's socket and is already quitting.
        guard service.listenProblem != .anotherCopyIsRunning else { return }
        // A launch to open a URL is not a "default" launch. The URL may arrive
        // before or after this point; `application(_:open:)` handles the later case.
        let isDefaultLaunch = notification.userInfo?[NSApplication.launchIsDefaultUserInfoKey] as? Bool ?? true
        if let request = LaunchRequest(arguments: CommandLine.arguments) ?? pendingRequest {
            perform(request)
        } else if isDefaultLaunch {
            // Opened by the user from Finder: show the window.
            settingsWindow.show(.general)
        }
        pendingRequest = nil
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            guard let request = LaunchRequest(url: url) else { continue }
            if finishedLaunching { perform(request) } else { pendingRequest = request }
        }
    }

    /// Opened again while running (Dock, Finder, Spotlight): show the window.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        settingsWindow.show(.general)
        return false
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }

    private func perform(_ request: LaunchRequest) {
        switch request {
        case .background: break
        case .settings: settingsWindow.show(.general)
        }
    }

    // MARK: Quit

    /// Stops capture and the adapter process, says goodbye to Notchako and
    /// removes the socket before the process ends.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        termination.applicationShouldTerminate() ? .terminateNow : .terminateLater
    }

    /// `kill` and Ctrl-C take the same path as Quit, so no adapter process
    /// is left behind and the socket file is removed.
    private func installSignalHandlers() {
        for signalNumber in [SIGTERM, SIGINT, SIGHUP] {
            signal(signalNumber, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: signalNumber, queue: .main)
            source.setEventHandler { [weak self] in self?.termination.requestQuit() }
            source.resume()
            signalSources.append(source)
        }
    }

    // MARK: LiveAudioServiceDelegate

    func liveAudioService(_ service: LiveAudioService, showWindow focus: LiveAudioService.WindowFocus) {
        settingsWindow.show(focus)
    }

    func liveAudioService(_ service: LiveAudioService, showCaptureIndicator visible: Bool) {
        if visible, indicator == nil, !termination.isTerminating {
            indicator = CaptureIndicator(
                openSettings: { [weak self] in self?.settingsWindow.show(.general) },
                quit: { [weak self] in self?.termination.requestQuit() })
        } else if !visible {
            indicator?.remove()
            indicator = nil
        }
    }

    func liveAudioServiceShouldQuit(_ service: LiveAudioService) {
        // An automatic quit must not tell a newly connected replacement host
        // that the user intentionally shut this extension down.
        termination.requestQuit(reason: .idle)
    }

    func liveAudioService(_ service: LiveAudioService, couldNotListen problem: LiveAudioService.ListenProblem) {
        // The socket is the single-instance lock: the copy that holds it stays.
        if problem == .anotherCopyIsRunning {
            log.notice("Another copy is running; quitting")
            termination.requestQuit(reason: .idle)
        }
    }
}
