import BrowserLiveAudioContract
import BrowserLiveAudioEngine
import Foundation
import NotchakoExtensionKit
import NotchakoExtensionRuntime
import Observation
import os

/// What only the app can do for the service.
@MainActor
public protocol LiveAudioServiceDelegate: AnyObject {
    /// Show the settings window. `.consent` brings the Allow button into view.
    func liveAudioService(_ service: LiveAudioService, showWindow focus: LiveAudioService.WindowFocus)
    /// Show or hide the menu bar item that says capture is running.
    func liveAudioService(_ service: LiveAudioService, showCaptureIndicator visible: Bool)
    /// Nothing needs the app any more (architecture section 9). The app quits,
    /// which calls `prepareToQuit()`.
    func liveAudioServiceShouldQuit(_ service: LiveAudioService)
    /// Listening for Notchako failed. Reported once; there is no retry.
    func liveAudioService(_ service: LiveAudioService, couldNotListen problem: LiveAudioService.ListenProblem)
}

/// Browser Live Audio's side of the connection to Notchako, and the rules
/// around it: consent first, power limits, sleep, and when to quit.
///
/// Only band levels, the signal flag, track text and small artwork ever leave
/// this process. Capture and analysis keep nothing and write nothing.
@MainActor
@Observable
public final class LiveAudioService {
    public enum WindowFocus: Equatable, Sendable {
        case general
        /// The Allow button in the Audio capture section.
        case consent
    }

    public enum ListenProblem: Equatable, Sendable {
        /// Another copy holds the socket. This copy should quit.
        case anotherCopyIsRunning
        /// The shared folder for the socket is not available (no team signature,
        /// or the App Group container could not be found).
        case noSocketFolder(String)
        case manifestUnreadable(String)
        case failed(String)
    }

    /// Commands this companion understands. Anything else is ignored by the kit.
    public static let commandTopics: Set<String> = ExtensionKitTopics.commands.union([
        AudioCaptureCommand.topic, NowPlayingSubscription.topic, PlaybackCommand.topic,
    ])
    /// The bundle identifier of the App Store edition. That edition only asks
    /// for levels (owner decision: its now playing stays as shipped), so the
    /// adapter never runs for it, even if such a host asked.
    public nonisolated static let appStoreHostIdentifier = "dev.fnsh.notchako"
    /// Level-rate caps, in readings per second.
    public static let lowPowerRate = 15
    public static let seriousThermalRate = 10

    // MARK: State the window shows

    /// The socket is open and Notchako can connect.
    public private(set) var isListening = false
    public private(set) var listenProblem: ListenProblem?
    public private(set) var isHostConnected = false
    /// What the audio tap is doing.
    public private(set) var captureState: AudioLevelMonitor.State = .stopped
    /// The now-playing adapter is running for Notchako.
    public private(set) var isFollowingNowPlaying = false
    /// Why the adapter is not running although Notchako asked for now playing.
    public private(set) var nowPlayingProblem: NowPlayingProblem?
    /// The app that plays, while now playing is followed.
    public private(set) var playingApplication: PlayingApplication?
    public private(set) var isPlaying = false
    public private(set) var hasCaptureConsent: Bool
    public private(set) var systemPermission: CompanionSettings.SystemPermission
    public private(set) var showsCaptureIndicator: Bool
    /// The report Notchako sees.
    public private(set) var status: ExtensionStatusReport
    public private(set) var isWindowOpen = false
    /// Debug builds only: made-up sound and track, no consent, no indicator.
    public let isSynthetic: Bool

    public var isCapturing: Bool { captureState == .running }

    @ObservationIgnored public weak var delegate: LiveAudioServiceDelegate?

    /// The kit's server, once listening. Tests hand it in-memory connections.
    public var companionServer: ExtensionCompanionServer? { server }

    // MARK: Parts

    @ObservationIgnored private let configuration: LiveAudioServiceConfiguration
    @ObservationIgnored private let levelMonitor: LevelMonitoring
    @ObservationIgnored private let nowPlayingMonitor: NowPlayingMonitoring
    @ObservationIgnored private let power: PowerConditions
    @ObservationIgnored private let settings: CompanionSettings
    @ObservationIgnored private let clock: ServiceClock
    @ObservationIgnored private let log = Logger(subsystem: "dev.fnsh.notchako.audio", category: "service")

    @ObservationIgnored private var server: ExtensionCompanionServer?
    @ObservationIgnored private var commandTask: Task<Void, Never>?
    @ObservationIgnored private var started = false
    @ObservationIgnored private var stopped = false
    @ObservationIgnored private var quitRequested = false
    @ObservationIgnored private var idleWork: ScheduledWork?
    @ObservationIgnored private var lastPublished: ExtensionStatusReport?

    // What Notchako asked for on the current connection.
    @ObservationIgnored private var hostSession: UUID?
    @ObservationIgnored private var captureRequest: AudioCaptureCommand?
    @ObservationIgnored private var nowPlayingWanted = false
    @ObservationIgnored private var suspendedByHost = false

    // Capture.
    private enum Blocked: Equatable { case systemDenied, failed }
    @ObservationIgnored private var captureBlocked: Blocked?
    @ObservationIgnored private var applied: CaptureSettings?
    @ObservationIgnored private var throttle = LevelThrottle(maximumRate: AudioCaptureCommand.rates.upperBound)
    @ObservationIgnored private var flushWork: ScheduledWork?
    @ObservationIgnored private var noSignalSent = false
    @ObservationIgnored private var activityID: UUID?
    @ObservationIgnored private var activityRenewal: ScheduledWork?
    @ObservationIgnored private var indicatorVisible = false

    // Now playing.
    @ObservationIgnored private var nowPlayingGeneration = 0
    @ObservationIgnored private var lastNowPlaying: NowPlayingEvent?
    @ObservationIgnored private var lastArtworkID: String?

    private struct CaptureSettings: Equatable {
        var bandCount: Int
        var rate: Int
    }

    public init(configuration: LiveAudioServiceConfiguration, dependencies: LiveAudioServiceDependencies) {
        self.configuration = configuration
        levelMonitor = dependencies.levelMonitor
        nowPlayingMonitor = dependencies.nowPlayingMonitor
        power = dependencies.power
        settings = CompanionSettings(store: dependencies.preferences)
        clock = dependencies.clock
        isSynthetic = configuration.isSynthetic
        hasCaptureConsent = settings.hasCaptureConsent
        systemPermission = settings.systemPermission
        showsCaptureIndicator = settings.showsCaptureIndicator
        status = ExtensionStatusReport(state: .ready)
        status = currentStatus()

        levelMonitor.onLevels = { [weak self] levels in
            Self.onMain { self?.received(levels) }
        }
        levelMonitor.onStateChange = { [weak self] state in
            Self.onMain { self?.captureStateChanged(state) }
        }
        power.onChange = { [weak self] in self?.powerChanged() }
    }

    // MARK: - Starting and stopping

    /// Opens the socket and waits for Notchako. Called once, at launch.
    public func start() {
        guard !started, !stopped else { return }
        started = true

        let manifest: ExtensionManifest
        do {
            manifest = try configuration.loadManifest()
        } catch {
            couldNotListen(.manifestUnreadable(Self.describe(error)))
            return
        }
        let directory: URL
        do {
            directory = try configuration.socketDirectory()
        } catch {
            couldNotListen(.noSocketFolder(Self.describe(error)))
            return
        }

        let server = ExtensionCompanionServer(
            manifest: manifest, socketName: BrowserLiveAudioExtension.descriptor.socketName,
            directory: directory, validator: configuration.validator, status: status,
            acceptedCommandTopics: Self.commandTopics, options: configuration.connectionOptions,
            onHostConnected: { [weak self] info in
                Task { @MainActor in self?.hostConnected(info) }
            },
            onHostGone: { [weak self] end in
                Task { @MainActor in self?.hostGone(end) }
            })
        do {
            try server.start()
        } catch ExtensionSocketError.alreadyListening {
            couldNotListen(.anotherCopyIsRunning)
            return
        } catch let error as ExtensionSocketError {
            switch error {
            case .unsafeDirectory, .pathTooLong: couldNotListen(.noSocketFolder(Self.describe(error)))
            default: couldNotListen(.failed(Self.describe(error)))
            }
            return
        } catch {
            couldNotListen(.failed(Self.describe(error)))
            return
        }
        self.server = server
        lastPublished = status
        isListening = true
        log.notice("Listening for Notchako")
        commandTask = Task { [weak self] in
            for await command in server.commands {
                guard let self else { return }
                self.handle(command)
            }
        }
        updateIdleTimer()
    }

    /// Stops capture and the adapter, says goodbye to a connected Notchako,
    /// and removes the socket. User quits report shutdown; automatic idle
    /// quits must allow a new host to reconnect instead of suppressing it.
    public func prepareToQuit(reason: ExtensionGoodbye.Reason = .shutdown) async {
        guard !stopped else { return }
        stopped = true
        idleWork?.cancel()
        idleWork = nil
        stopAllWork()
        let server = self.server
        await server?.stop(reason)
        commandTask?.cancel()
        isListening = false
        isHostConnected = false
        hostSession = nil
        updateIndicator()
    }

    // MARK: - From the app

    /// The settings window opened or closed. An open window keeps the app running.
    public func setWindowOpen(_ open: Bool) {
        guard open != isWindowOpen else { return }
        isWindowOpen = open
        updateIdleTimer()
    }

    /// The user pressed Allow in the window.
    public func grantCaptureConsent() {
        settings.hasCaptureConsent = true
        hasCaptureConsent = true
        log.notice("Capture consent given")
        applyCapture()
    }

    /// The user withdrew consent. Capture stops at once.
    public func withdrawCaptureConsent() {
        settings.hasCaptureConsent = false
        hasCaptureConsent = false
        log.notice("Capture consent withdrawn")
        applyCapture()
    }

    public func setShowsCaptureIndicator(_ shows: Bool) {
        settings.showsCaptureIndicator = shows
        showsCaptureIndicator = shows
        updateIndicator()
    }

    /// The Mac is going to sleep or the screen locked. Capture stops and stays
    /// off until Notchako asks again after wake.
    public func systemWillSleep() {
        guard captureRequest != nil else { return }
        captureRequest = nil
        captureBlocked = nil
        applyCapture()
    }

    // MARK: - Connection

    private func hostConnected(_ info: ExtensionCompanionServer.HostInfo) {
        // An old connected callback can arrive after the host already left.
        guard !stopped, !quitRequested, server?.host?.session == info.session else { return }
        adoptCurrentHost()
    }

    /// Commands may arrive before the connected callback, and callbacks from
    /// the previous host may still be queued when a replacement connects.
    private func adoptCurrentHost() {
        guard let session = server?.host?.session, session != hostSession else { return }
        if hostSession != nil { stopAllWork() }
        hostSession = session
        isHostConnected = true
        log.notice("Notchako connected")
        publishStatus()
        updateIdleTimer()
    }

    /// Notchako said goodbye or the connection dropped. Capture and the
    /// adapter exist only for Notchako, so both stop at once.
    private func hostGone(_ end: ExtensionConnectionEnd) {
        guard !stopped else { return }
        // The old callback must not quit or clear a replacement host's work.
        if server?.host != nil {
            adoptCurrentHost()
            return
        }
        isHostConnected = false
        hostSession = nil
        stopAllWork()
        switch end {
        case .goodbye(let reason, fromPeer: true):
            log.notice("Notchako said goodbye (\(reason.rawValue, privacy: .public))")
            if reason == .hostQuit || reason == .disabled, !isWindowOpen {
                requestQuit()
                return
            }
        case .goodbye:
            break
        case .lost(let error):
            log.notice("Connection to Notchako lost (\(error.code, privacy: .public))")
        }
        updateIdleTimer()
    }

    private var hostIsConnected: Bool { server?.isHostConnected == true }

    /// False for the App Store edition, told apart by the identifier it
    /// announced and by the one its signature carries.
    private var hostMayUseNowPlaying: Bool {
        guard let host = server?.host else { return false }
        return Self.mayUseNowPlaying(announced: host.hello.hostBundleIdentifier,
                                     signed: host.identity.bundleIdentifier)
    }

    nonisolated static func mayUseNowPlaying(announced: String, signed: String?) -> Bool {
        announced != appStoreHostIdentifier && signed != appStoreHostIdentifier
    }

    private func handle(_ command: ExtensionCommand) {
        guard let server, !stopped, !quitRequested else { return }
        adoptCurrentHost()
        switch command.topic {
        case ExtensionLifecycleCommand.topic:
            guard let lifecycle = server.decode(command, as: ExtensionLifecycleCommand.self) else { return }
            handle(lifecycle)
        case AudioCaptureCommand.topic:
            guard let capture = server.decode(command, as: AudioCaptureCommand.self) else { return }
            // A command still queued from a connection that ended is not acted on.
            guard hostIsConnected else { return }
            handle(capture)
        case NowPlayingSubscription.topic:
            guard let subscription = server.decode(command, as: NowPlayingSubscription.self) else { return }
            guard hostIsConnected else { return }
            guard hostMayUseNowPlaying else {
                log.notice("Now playing is not offered to the App Store edition")
                return
            }
            nowPlayingWanted = subscription.enabled
            applyNowPlaying()
        case PlaybackCommand.topic:
            guard let playback = server.decode(command, as: PlaybackCommand.self) else { return }
            guard hostIsConnected, hostMayUseNowPlaying else { return }
            nowPlayingMonitor.send(playback)
        default:
            break
        }
    }

    private func handle(_ command: ExtensionLifecycleCommand) {
        switch command.action {
        case .suspend:
            suspendedByHost = true
            captureRequest = nil
            nowPlayingWanted = false
            applyCapture()
            applyNowPlaying()
        case .resume:
            // Notchako sends again what it wants.
            suspendedByHost = false
            applyCapture()
            applyNowPlaying()
        case .shutdown:
            stopAllWork()
            Task { [weak self] in
                await self?.server?.disconnectHost(.shutdown)
                guard let self else { return }
                if self.isWindowOpen { self.updateIdleTimer() } else { self.requestQuit() }
            }
        case .openSettings:
            delegate?.liveAudioService(self, showWindow: .general)
        case .reportStatus:
            publishStatus(force: true)
        case .requestPermission:
            // Only shows the window at the Allow button. macOS asks on its own
            // the first time the tap starts after the user agreed.
            if command.permission == .systemAudioCapture {
                delegate?.liveAudioService(self, showWindow: .consent)
            }
        }
    }

    private func handle(_ command: AudioCaptureCommand) {
        if command.enabled {
            let bands = min(max(command.bandCount, AudioCaptureCommand.bandCounts.lowerBound),
                            AudioCaptureCommand.bandCounts.upperBound)
            let rate = min(max(command.maximumRate, AudioCaptureCommand.rates.lowerBound),
                           AudioCaptureCommand.rates.upperBound)
            captureRequest = AudioCaptureCommand(enabled: true, bandCount: bands, maximumRate: rate)
            // A new request tries again after a refusal or a failure.
            captureBlocked = nil
        } else {
            captureRequest = nil
            captureBlocked = nil
        }
        applyCapture()
    }

    /// Everything that runs for Notchako stops, and what it asked for is forgotten.
    private func stopAllWork() {
        captureRequest = nil
        captureBlocked = nil
        nowPlayingWanted = false
        suspendedByHost = false
        applyCapture()
        applyNowPlaying()
    }

    // MARK: - Capture

    private var hasConsent: Bool { isSynthetic || hasCaptureConsent }

    private var isThermalCritical: Bool { power.thermalState == .critical }

    /// Rate cap from Low Power Mode and the thermal state.
    private var rateCap: Int {
        var cap = AudioCaptureCommand.rates.upperBound
        if power.isLowPowerModeEnabled { cap = min(cap, Self.lowPowerRate) }
        if power.thermalState == .serious { cap = min(cap, Self.seriousThermalRate) }
        return cap
    }

    /// What capture should be doing now, or nil for off.
    private func desiredCapture() -> CaptureSettings? {
        guard !stopped, let request = captureRequest, !suspendedByHost, hasConsent,
              captureBlocked == nil, !isThermalCritical else { return nil }
        return CaptureSettings(bandCount: request.bandCount, rate: min(request.maximumRate, rateCap))
    }

    /// Brings the tap in line with `desiredCapture()`.
    private func applyCapture() {
        let target = desiredCapture()
        if target != applied {
            let wasRunning = applied != nil
            applied = target
            resetLevels(rate: target?.rate)
            if let target {
                levelMonitor.start(bandCount: target.bandCount, maximumRate: target.rate)
            } else if wasRunning {
                levelMonitor.stop()
                endActivity()
                captureState = levelMonitor.state
                updateIndicator()
            }
        }
        publishStatus()
        updateIdleTimer()
    }

    private func captureStateChanged(_ state: AudioLevelMonitor.State) {
        // A report from a tap that was already stopped changes nothing.
        guard applied != nil || state == .stopped else { return }
        captureState = state
        switch state {
        case .running:
            captureBlocked = nil
            if systemPermission == .denied { setSystemPermission(.unknown) }
            beginActivity()
        case .permissionDenied:
            log.notice("macOS refused system audio recording")
            if !isSynthetic { setSystemPermission(.denied) }
            captureBlocked = .systemDenied
            applyCapture()
        case .failed:
            captureBlocked = .failed
            applyCapture()
        case .stopped:
            endActivity()
        }
        updateIndicator()
        publishStatus()
    }

    private func setSystemPermission(_ permission: CompanionSettings.SystemPermission) {
        guard permission != systemPermission else { return }
        settings.systemPermission = permission
        systemPermission = permission
    }

    private func powerChanged() {
        applyCapture()
    }

    private func resetLevels(rate: Int?) {
        flushWork?.cancel()
        flushWork = nil
        noSignalSent = false
        throttle = LevelThrottle(maximumRate: rate ?? AudioCaptureCommand.rates.upperBound)
    }

    /// Levels from the tap: passed on at most at the requested rate, always
    /// as replaceable messages. Silence is said once, then nothing is sent
    /// until sound returns.
    private func received(_ levels: AudioLevels) {
        guard let applied, levels.levels.count == applied.bandCount else { return }
        if levels.signal {
            noSignalSent = false
            if !isSynthetic, systemPermission != .granted { setSystemPermission(.granted); publishStatus() }
            offer(levels)
        } else {
            guard !noSignalSent else { return }
            noSignalSent = true
            offer(AudioLevels(levels: [Float](repeating: 0, count: applied.bandCount), signal: false))
        }
    }

    private func offer(_ levels: AudioLevels) {
        switch throttle.offer(levels, at: clock.now) {
        case .deliver(let levels):
            send(levels)
        case .flush(let delay):
            flushWork?.cancel()
            flushWork = clock.schedule(after: delay) { [weak self] in self?.flushLevels() }
        case .none:
            break
        }
    }

    private func flushLevels() {
        flushWork = nil
        guard applied != nil, let levels = throttle.flush(at: clock.now) else { return }
        send(levels)
    }

    private func send(_ levels: AudioLevels) {
        guard let event = try? ExtensionEvent(levels.event) else { return }
        try? server?.send(event, replaceable: true)
    }

    // MARK: - Activity

    private func beginActivity() {
        guard activityID == nil, hostIsConnected else { return }
        activityID = UUID()
        renewActivity()
    }

    private func renewActivity() {
        activityRenewal?.cancel()
        activityRenewal = nil
        guard let id = activityID else { return }
        let request = ExtensionActivityRequest(id: id, kind: .visualization, priority: .ambient,
                                               timeToLive: configuration.activityTimeToLive)
        if let event = try? ExtensionEvent(request) { try? server?.send(event) }
        activityRenewal = clock.schedule(after: configuration.activityRenewalInterval) { [weak self] in
            self?.renewActivity()
        }
    }

    private func endActivity() {
        activityRenewal?.cancel()
        activityRenewal = nil
        guard let id = activityID else { return }
        activityID = nil
        if let event = try? ExtensionEvent(ExtensionActivityEnd(id: id)) { try? server?.send(event) }
    }

    // MARK: - Indicator

    private func updateIndicator() {
        let visible = !stopped && captureState == .running && !isSynthetic && showsCaptureIndicator
        guard visible != indicatorVisible else { return }
        indicatorVisible = visible
        delegate?.liveAudioService(self, showCaptureIndicator: visible)
    }

    // MARK: - Now playing

    private func applyNowPlaying() {
        let wanted = nowPlayingWanted && !suspendedByHost && !stopped
        if wanted, !isFollowingNowPlaying {
            isFollowingNowPlaying = true
            nowPlayingGeneration += 1
            lastNowPlaying = nil
            lastArtworkID = nil
            nowPlayingProblem = nil
            let generation = nowPlayingGeneration
            nowPlayingMonitor.start({ [weak self] update in
                Self.onMain { self?.nowPlayingChanged(update, generation: generation) }
            }, problem: { [weak self] problem in
                Self.onMain { self?.nowPlayingFailed(problem, generation: generation) }
            })
        } else if !wanted, isFollowingNowPlaying {
            isFollowingNowPlaying = false
            nowPlayingGeneration += 1
            nowPlayingMonitor.stop()
            lastNowPlaying = nil
            lastArtworkID = nil
            playingApplication = nil
            isPlaying = false
            if nowPlayingProblem != nil {
                nowPlayingProblem = nil
                publishStatus()
            }
        }
        updateIdleTimer()
    }

    private func nowPlayingFailed(_ problem: NowPlayingProblem, generation: Int) {
        guard generation == nowPlayingGeneration, isFollowingNowPlaying else { return }
        nowPlayingProblem = problem
        publishStatus()
    }

    private func nowPlayingChanged(_ update: NowPlayingUpdate, generation: Int) {
        guard generation == nowPlayingGeneration, isFollowingNowPlaying else { return }
        playingApplication = update.application
        isPlaying = update.info?.playing ?? false

        let event = update.event
        if event != lastNowPlaying, let message = try? ExtensionEvent(event) {
            lastNowPlaying = event
            try? server?.send(message, replaceable: true)
        }
        // The image follows the event that names it, once per identifier.
        if let artwork = update.artwork, artwork.id == update.artworkID, artwork.id != lastArtworkID,
           let message = try? ExtensionEvent(artwork.event) {
            lastArtworkID = artwork.id
            try? server?.send(message, replaceable: true)
        }
    }

    // MARK: - Status

    /// The report for Notchako, derived from the current facts.
    func currentStatus() -> ExtensionStatusReport {
        let permission: ExtensionPermissionStatus
        if isSynthetic {
            permission = .unknown
        } else if !hasCaptureConsent {
            permission = .notDetermined
        } else {
            switch systemPermission {
            case .granted: permission = .granted
            case .denied: permission = .denied
            case .unknown: permission = .unknown
            }
        }
        let permissions: [ExtensionPermission: ExtensionPermissionStatus] = [.systemAudioCapture: permission]

        if suspendedByHost {
            return ExtensionStatusReport(state: .suspended, permissions: permissions, detail: "suspendedByHost")
        }
        switch nowPlayingProblem {
        case .untrustedApp:
            return ExtensionStatusReport(state: .error, permissions: permissions, detail: "nowPlayingUntrusted",
                                         message: "Browser Live Audio failed its own signature check. Reinstall it.")
        case .helperDidNotStart:
            return ExtensionStatusReport(state: .error, permissions: permissions, detail: "nowPlayingFailed",
                                         message: "Now playing could not start.")
        case nil:
            break
        }
        guard captureRequest != nil else {
            return ExtensionStatusReport(state: .ready, permissions: permissions)
        }
        if !hasConsent {
            return ExtensionStatusReport(state: .permissionRequired, permissions: permissions, detail: "consentRequired",
                                         message: "Open Browser Live Audio and choose Allow to turn on live bars.")
        }
        if captureBlocked == .systemDenied {
            return ExtensionStatusReport(state: .permissionRequired, permissions: permissions, detail: "systemAudioDenied",
                                         message: "macOS did not allow system audio recording for Browser Live Audio.")
        }
        if isThermalCritical {
            return ExtensionStatusReport(state: .suspended, permissions: permissions, detail: "thermalCritical",
                                         message: "Paused while the Mac is very hot.")
        }
        if captureBlocked == .failed {
            return ExtensionStatusReport(state: .error, permissions: permissions, detail: "captureFailed",
                                         message: "Audio capture could not start.")
        }
        if captureState == .running {
            let reduced = (applied?.rate ?? 0) < (captureRequest?.maximumRate ?? 0)
            return ExtensionStatusReport(state: .active, permissions: permissions, detail: reduced ? "reducedRate" : nil)
        }
        return ExtensionStatusReport(state: .ready, permissions: permissions)
    }

    /// Sends the status when it changed, or always when `force` is set.
    private func publishStatus(force: Bool = false) {
        let report = currentStatus()
        if report != status { status = report }
        guard let server, force || report != lastPublished else { return }
        lastPublished = report
        server.updateStatus(report)
    }

    // MARK: - Quitting

    /// Architecture section 9: quit 20 seconds after the last of a connected
    /// host, an open window and running work. The timer exists only then.
    private func updateIdleTimer() {
        if isBusy || stopped || quitRequested {
            idleWork?.cancel()
            idleWork = nil
            return
        }
        guard idleWork == nil else { return }
        idleWork = clock.schedule(after: configuration.idleQuitDelay) { [weak self] in
            guard let self else { return }
            self.idleWork = nil
            if !self.isBusy { self.requestQuit() }
        }
    }

    private var isBusy: Bool {
        hostIsConnected || isWindowOpen || applied != nil || isFollowingNowPlaying
    }

    private func requestQuit() {
        guard !quitRequested, !stopped else { return }
        quitRequested = true
        idleWork?.cancel()
        idleWork = nil
        delegate?.liveAudioServiceShouldQuit(self)
    }

    private func couldNotListen(_ problem: ListenProblem) {
        listenProblem = problem
        log.error("Not listening for Notchako: \(String(describing: problem), privacy: .public)")
        delegate?.liveAudioService(self, couldNotListen: problem)
        updateIdleTimer()
    }

    // MARK: - Helpers

    /// Callbacks from the engine arrive on the main queue; anything else is
    /// moved there.
    nonisolated static func onMain(_ work: @escaping @MainActor () -> Void) {
        if Thread.isMainThread {
            MainActor.assumeIsolated(work)
        } else {
            Task { @MainActor in work() }
        }
    }

    private static func describe(_ error: Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? String(describing: error)
    }
}
