import Foundation
import NotchakoExtensionKit
import NotchakoExtensionRuntime
import NotchWhoContract
import NotchWhoEngine
import Observation
import os

/// Which screen the companion's window should show.
public enum NotchWhoWindowScreen: Equatable, Sendable {
    case settings
    /// The facial profile setup screen. The user starts enrollment there; it is never started remotely.
    case enrollment
    /// The settings screen with a line explaining how to allow the camera in System Settings.
    case cameraPermission
}

/// Why NotchWho is not listening for Notchako. Reported once; nothing retries.
public enum NotchWhoListenProblem: Equatable, Sendable {
    /// `manifest.json` is missing from the app or not valid.
    case manifestUnavailable
    /// No socket folder: this copy is not signed by a team, or the shared folder is not available.
    case noSocketFolder
    /// Another copy of NotchWho already holds the socket.
    case anotherCopyRunning
    /// Anything else, as a short error code.
    case failed(String)
}

/// What only the app can do.
@MainActor
public protocol NotchWhoServiceDelegate: AnyObject {
    func notchWhoService(_ service: NotchWhoService, show screen: NotchWhoWindowScreen)
    /// The app should quit now (the service has already decided it may).
    func notchWhoServiceShouldQuit(_ service: NotchWhoService)
    func notchWhoService(_ service: NotchWhoService, couldNotListen problem: NotchWhoListenProblem)
}

/// The companion's connection to Notchako and its lifecycle rules
/// (architecture sections 5 to 9).
///
/// It listens from launch, mirrors the engine's phases as one notch activity per
/// session, keeps Notchako's status card current, runs Notchako's commands, and
/// decides when the app may quit. It sends only `NotchWhoPhaseEvent`,
/// `NotchWhoStatusEvent` and the kit's own status and activity messages: phases,
/// booleans and permission states. Nothing about a face ever leaves through here.
@Observable
@MainActor
public final class NotchWhoService {
    /// How long the app stays with no host, no window and no session before it
    /// quits (architecture section 9). The default for `idleQuitDelay`.
    public nonisolated static let idleQuitDelay: TimeInterval = 20
    /// The longest lifetime the kit lets an activity ask for.
    public static let activityTimeToLive = ExtensionActivityRequest.maximumTimeToLive
    /// Renewals come well before any expiry, including a host that shortens the lifetime.
    public static let activityRenewalInterval: TimeInterval = 30
    /// A result (welcome, unrecognized, camera unavailable…) stays in the notch this long
    /// once the engine is done with it, then the activity ends.
    public static let resultHold: TimeInterval = 1.6
    /// Commands NotchWho understands. The kit drops any other topic.
    public static var acceptedCommandTopics: Set<String> {
        ExtensionKitTopics.commands.union([NotchWhoCommand.topic])
    }

    // MARK: State the window shows

    /// Notchako has finished the handshake and is connected.
    public private(set) var isHostConnected = false
    /// Notchako's mirror is using the camera; NotchWho must not start it.
    public private(set) var hostCameraBusy = false
    /// Between Notchako's suspend and resume.
    public private(set) var isSuspended = false
    /// Set when listening could not start.
    public private(set) var listenProblem: NotchWhoListenProblem?
    public private(set) var isWindowOpen = false
    /// The camera authorization as macOS reports it, read without prompting.
    public private(set) var cameraPermission: ExtensionPermissionStatus

    @ObservationIgnored public weak var delegate: (any NotchWhoServiceDelegate)?
    @ObservationIgnored public let engine: any NotchWhoEngineControlling

    // MARK: Internals

    @ObservationIgnored private let camera: any CameraAuthorizing
    @ObservationIgnored private let loadManifest: () throws -> ExtensionManifest
    @ObservationIgnored private let validator: ExtensionSecurityValidator
    @ObservationIgnored private let socketDirectory: (ExtensionSecurityValidator) throws -> URL
    @ObservationIgnored let clock: any ExtensionClock
    /// This service's quit delay; `NotchWhoService.idleQuitDelay` unless a check asks for a shorter one.
    @ObservationIgnored public let idleQuitDelay: TimeInterval
    @ObservationIgnored private let connectionOptions: ExtensionConnectionOptions
    @ObservationIgnored private let log = Logger(subsystem: "dev.fnsh.notchwho", category: "service")

    @ObservationIgnored private(set) var server: ExtensionCompanionServer?
    @ObservationIgnored private var commandLoop: Task<Void, Never>?
    @ObservationIgnored private var started = false
    @ObservationIgnored private(set) var stopped = false
    @ObservationIgnored private var quitRequested = false
    /// The handshake session of the host this service last saw connect.
    @ObservationIgnored private var hostSession: UUID?
    /// The facts the last status messages were made from.
    @ObservationIgnored private var sentFacts: NotchWhoStatusFacts?

    /// The notch activity of the session on screen, while a host is connected.
    @ObservationIgnored var activity: UUID?
    @ObservationIgnored var renewal: Task<Void, Never>?
    @ObservationIgnored var resultHoldTimer: Task<Void, Never>?
    /// The running test was asked for by Notchako, so it ends when Notchako goes away.
    @ObservationIgnored var hostStartedTest = false

    /// Exists only while waiting to quit.
    @ObservationIgnored private var idleTimer: Task<Void, Never>?

    /// Commands on a known topic whose body did not validate.
    @ObservationIgnored private(set) var rejectedCommands = 0
    /// Every event handed to the connection, in order. Tests only.
    @ObservationIgnored var onSend: ((ExtensionEvent) -> Void)?

    /// - Parameters:
    ///   - engine: the engine controller (`NotchWhoController` in the app).
    ///   - camera: reads and requests camera access.
    ///   - manifest: loads the manifest the welcome carries.
    ///   - validator: decides which hosts are trusted.
    ///   - socketDirectory: where the socket lives; defaults to the team's shared folder.
    ///   - clock: drives the renewal, result-hold and quit timers.
    ///   - idleQuitDelay: how long to wait with nothing to do before quitting.
    public init(engine: any NotchWhoEngineControlling,
                camera: any CameraAuthorizing = SystemCameraAuthorization(),
                manifest: @escaping () throws -> ExtensionManifest = NotchWhoService.bundledManifest,
                validator: ExtensionSecurityValidator = NotchWhoService.defaultValidator(),
                socketDirectory: @escaping (ExtensionSecurityValidator) throws -> URL = NotchWhoService.defaultSocketDirectory,
                clock: any ExtensionClock = ExtensionSystemClock(),
                connectionOptions: ExtensionConnectionOptions = ExtensionConnectionOptions(),
                idleQuitDelay: TimeInterval = NotchWhoService.idleQuitDelay) {
        self.engine = engine
        self.camera = camera
        loadManifest = manifest
        self.validator = validator
        self.socketDirectory = socketDirectory
        self.clock = clock
        self.connectionOptions = connectionOptions
        self.idleQuitDelay = max(0, idleQuitDelay)
        cameraPermission = camera.status()
    }

    // MARK: - Defaults

    /// `Contents/Resources/manifest.json` of the running app. Debug builds may
    /// point `NOTCHWHO_MANIFEST` at a manifest file, so the bare executable can run.
    public nonisolated static func bundledManifest() throws -> ExtensionManifest {
        #if DEBUG
        if let path = ProcessInfo.processInfo.environment["NOTCHWHO_MANIFEST"], !path.isEmpty {
            let url = URL(fileURLWithPath: path)
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
            guard size <= ExtensionManifest.maximumFileBytes else {
                throw ExtensionError.invalidManifest("The manifest is too large.")
            }
            return try ExtensionManifest.decode(Data(contentsOf: url))
        }
        #endif
        return try ExtensionDiscovery.readManifest(inBundleAt: Bundle.main.bundleURL)
    }

    /// The release policy. A debug build without a team uses the development
    /// policy instead, so two local builds can talk (architecture section 11).
    public nonisolated static func defaultValidator() -> ExtensionSecurityValidator {
        let release = ExtensionSecurityValidator()
        #if DEBUG
        if release.ownTeamIdentifier == nil { return ExtensionSecurityValidator(policy: .development()) }
        #endif
        return release
    }

    public nonisolated static func defaultSocketDirectory(_ validator: ExtensionSecurityValidator) throws -> URL {
        try ExtensionSocketDirectory.resolve(teamIdentifier: validator.ownTeamIdentifier)
    }

    // MARK: - Start and stop

    /// Starts listening for Notchako. Called once at launch.
    public func start() {
        start(listening: true)
    }

    /// `listening: false` builds the server without a socket, for tests that
    /// hand it a transport themselves.
    func start(listening: Bool) {
        guard !started, !stopped else { return }
        started = true
        engine.onPhaseChange = { [weak self] phase in self?.phaseChanged(phase) }
        engine.captureIsAllowed = { [weak self] in !(self?.hostCameraBusy ?? false) }
        observeEngine()
        let facts = currentFacts()
        sentFacts = facts
        cameraPermission = facts.camera
        defer { evaluateLifetime() }

        let manifest: ExtensionManifest
        do { manifest = try loadManifest() } catch {
            return couldNotListen(.manifestUnavailable)
        }
        let directory: URL
        do { directory = try socketDirectory(validator) } catch {
            return couldNotListen(.noSocketFolder)
        }
        let server = ExtensionCompanionServer(
            manifest: manifest, socketName: NotchWhoExtension.descriptor.socketName, directory: directory,
            validator: validator, status: facts.report, acceptedCommandTopics: Self.acceptedCommandTopics,
            options: connectionOptions,
            onHostConnected: { [weak self] info in
                let session = info.session
                Task { @MainActor [weak self] in self?.hostConnected(session: session) }
            },
            onHostGone: { [weak self] end in
                Task { @MainActor [weak self] in self?.hostGone(end) }
            })
        if listening {
            do {
                try server.start()
            } catch ExtensionSocketError.alreadyListening {
                return couldNotListen(.anotherCopyRunning)
            } catch let error as ExtensionError {
                return couldNotListen(.failed(error.code))
            } catch {
                return couldNotListen(.failed("socket"))
            }
        }
        self.server = server
        commandLoop = Task { @MainActor [weak self] in
            for await command in server.commands {
                guard let self else { return }
                await self.handle(command)
            }
        }
        log.info("Listening for Notchako.")
    }

    /// Tests: serves a connection that did not come through the socket.
    func accept(_ transport: any ExtensionTransport) {
        server?.accept(transport)
    }

    /// Stops sessions, says goodbye and removes the socket file. Call before
    /// the app quits. User quits report shutdown; automatic idle quits allow
    /// a replacement host to reconnect.
    public func stop(reason: ExtensionGoodbye.Reason = .shutdown) async {
        guard !stopped else { return }
        stopped = true
        idleTimer?.cancel()
        idleTimer = nil
        await engine.stopAndWait()
        endActivity()
        if let server { await server.stop(reason) }
        commandLoop?.cancel()
        commandLoop = nil
        server = nil
        isHostConnected = false
        hostSession = nil
    }

    private func couldNotListen(_ problem: NotchWhoListenProblem) {
        guard listenProblem == nil else { return }
        listenProblem = problem
        switch problem {
        case .manifestUnavailable: log.error("Not listening: the manifest is not available.")
        case .noSocketFolder: log.error("Not listening: no socket folder for this build.")
        case .anotherCopyRunning: log.notice("Not listening: another copy is running.")
        case .failed(let code): log.error("Not listening: \(code, privacy: .public)")
        }
        delegate?.notchWhoService(self, couldNotListen: problem)
    }

    // MARK: - Window and app

    /// The app's window opened or closed. The window itself cancels its sessions on close.
    public func setWindowOpen(_ open: Bool) {
        guard open != isWindowOpen else { return }
        isWindowOpen = open
        evaluateLifetime()
    }

    /// Re-reads the facts (for example the camera permission when the app becomes
    /// active) and sends them if something changed.
    public func refreshStatus() {
        publishStatus()
    }

    // MARK: - Host connection

    private func hostConnected(session: UUID) {
        guard !stopped, hostSession != session else { return }
        hostSession = session
        isHostConnected = true
        // A new host starts fresh: it tells us again when its mirror has the camera.
        hostCameraBusy = false
        isSuspended = false
        dropActivity()
        log.info("Notchako connected.")
        publishStatus(force: true)
        if engine.phase != .idle, engine.isSessionRunning { phaseChanged(engine.phase) }
        evaluateLifetime()
    }

    /// Commands can be read before the connected callback arrives.
    private func adoptCurrentHost() {
        if let session = server?.host?.session, session != hostSession { hostConnected(session: session) }
    }

    private func hostGone(_ end: ExtensionConnectionEnd) {
        guard !stopped else { return }
        if server?.isHostConnected == true, server?.host?.session != hostSession {
            // A newer host already took over; only the old host's test ends.
            adoptCurrentHost()
        } else {
            isHostConnected = false
            hostSession = nil
            hostCameraBusy = false
            isSuspended = false
        }
        // The host drops every activity of a connection that ended.
        dropActivity()
        if hostStartedTest {
            hostStartedTest = false
            if engine.isSessionRunning { engine.cancel() }
        }
        switch end {
        case .goodbye(let reason, let fromPeer):
            log.info("Notchako said goodbye: \(reason.rawValue, privacy: .public) (from host: \(fromPeer, privacy: .public))")
        case .lost(let error):
            log.info("Lost Notchako: \(error.code, privacy: .public)")
        }
        publishStatus()
        if case .goodbye(let reason, fromPeer: true) = end, reason == .hostQuit || reason == .disabled,
           !isWindowOpen, !isHostConnected {
            // Notchako quit or the extension was turned off: nothing left to do.
            if engine.isSessionRunning { engine.cancel() }
            return requestQuit()
        }
        evaluateLifetime()
    }

    // MARK: - Commands

    func handle(_ command: ExtensionCommand) async {
        guard let server, !stopped else { return }
        adoptCurrentHost()
        if command.carries(NotchWhoCommand.self) {
            guard let payload = server.decode(command, as: NotchWhoCommand.self) else { return rejected(command) }
            handle(payload.action)
        } else if command.carries(ExtensionLifecycleCommand.self) {
            guard let payload = server.decode(command, as: ExtensionLifecycleCommand.self) else { return rejected(command) }
            await handle(payload)
        }
    }

    private func rejected(_ command: ExtensionCommand) {
        rejectedCommands += 1
        log.notice("Dropped a malformed \(command.topic, privacy: .public) command.")
    }

    private func handle(_ action: NotchWhoCommand.Action) {
        log.info("Command: \(action.rawValue, privacy: .public)")
        switch action {
        case .startTest:
            startTestFromHost()
        case .cancel:
            engine.cancel()
        case .openEnrollment:
            delegate?.notchWhoService(self, show: .enrollment)
        case .hostCameraBusy:
            hostCameraBusy = true
            if engine.isSessionRunning { engine.cancel() }
        case .hostCameraFree:
            hostCameraBusy = false
        }
        publishStatus()
    }

    private func startTestFromHost() {
        guard !isSuspended else { return }
        // Only `requestPermission` may ask macOS for the camera. The engine would
        // ask on its own when it was never asked, so the test waits for that.
        guard camera.status() != .notDetermined else {
            log.notice("Test not started: camera access was never asked for.")
            return
        }
        hostStartedTest = true
        let engine = engine
        Task { @MainActor in await engine.testRecognition() }
    }

    private func handle(_ lifecycle: ExtensionLifecycleCommand) async {
        log.info("Lifecycle: \(lifecycle.action.rawValue, privacy: .public)")
        switch lifecycle.action {
        case .suspend:
            isSuspended = true
            engine.cancel()
            publishStatus()
        case .resume:
            // Sessions are always explicit, so nothing restarts here.
            isSuspended = false
            publishStatus()
        case .shutdown:
            await shutdownForHost()
        case .openSettings:
            delegate?.notchWhoService(self, show: .settings)
        case .reportStatus:
            publishStatus(force: true)
        case .requestPermission:
            await requestPermission(lifecycle.permission)
        }
    }

    private func shutdownForHost() async {
        await engine.stopAndWait()
        await server?.disconnectHost(.shutdown)
        if isWindowOpen {
            // The user is using the window; it decides when the app quits.
            evaluateLifetime()
        } else {
            requestQuit()
        }
    }

    /// The only place NotchWho asks macOS for a permission on Notchako's behalf,
    /// and only because the user clicked in Notchako.
    private func requestPermission(_ permission: ExtensionPermission?) async {
        guard permission == .camera else { return }
        if camera.status() == .notDetermined {
            _ = await camera.requestAccess()
            publishStatus()
        } else {
            // Already answered: only System Settings can change it now.
            delegate?.notchWhoService(self, show: .cameraPermission)
            publishStatus(force: true)
        }
    }

    // MARK: - Status

    func currentFacts() -> NotchWhoStatusFacts {
        NotchWhoStatusFacts(recognitionEnabled: engine.enabled, modelsReady: engine.modelsReady,
                            hasProfile: engine.hasProfile, busy: engine.isBusy,
                            sessionRunning: engine.isSessionRunning, suspended: isSuspended,
                            camera: camera.status())
    }

    /// Sends both status messages when a fact changed, or always when `force`.
    /// The report is stored even without a host, so the next welcome is current.
    func publishStatus(force: Bool = false) {
        guard started, !stopped else { return }
        let facts = currentFacts()
        if cameraPermission != facts.camera { cameraPermission = facts.camera }
        guard force || facts != sentFacts else { return }
        sentFacts = facts
        let report = facts.report
        if let server {
            if server.isHostConnected, let event = try? ExtensionEvent(report) { onSend?(event) }
            server.updateStatus(report)
        }
        sendEvent(facts.statusEvent, replaceable: true)
    }

    /// Re-sends the status whenever a fact the engine owns changes.
    private func observeEngine() {
        guard !stopped else { return }
        withObservationTracking {
            _ = (engine.enabled, engine.modelsReady, engine.hasProfile, engine.isBusy,
                 engine.isSessionRunning, engine.phase)
        } onChange: { [weak self] in
            // Runs before the change lands; read the new values on the next turn.
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.observeEngine()
                self.publishStatus()
                self.evaluateLifetime()
            }
        }
    }

    // MARK: - Sending

    func sendEvent<P: ExtensionPayload>(_ payload: P, replaceable: Bool) {
        guard let server, server.isHostConnected else { return }
        guard let event = try? ExtensionEvent(payload) else {
            log.error("Could not encode \(P.topic, privacy: .public).")
            return
        }
        onSend?(event)
        do {
            try server.send(event, replaceable: replaceable)
        } catch let error as ExtensionError {
            log.notice("Not sent: \(P.topic, privacy: .public) (\(error.code, privacy: .public))")
        } catch {
            log.notice("Not sent: \(P.topic, privacy: .public)")
        }
    }

    /// Forgets the activity without telling the host (it already dropped it, or is gone).
    func dropActivity() {
        activity = nil
        renewal?.cancel()
        renewal = nil
    }

    func cancelResultHold() {
        resultHoldTimer?.cancel()
        resultHoldTimer = nil
    }

    // MARK: - Lifetime

    private func requestQuit() {
        guard !quitRequested, !stopped else { return }
        quitRequested = true
        idleTimer?.cancel()
        idleTimer = nil
        log.info("Quitting.")
        delegate?.notchWhoServiceShouldQuit(self)
    }

    /// True while waiting out the idle delay. The timer exists only then.
    var isWaitingToQuit: Bool { idleTimer != nil }

    /// Starts the quit timer once nothing needs the app, and drops it as soon as something does.
    func evaluateLifetime() {
        guard started, !stopped, !quitRequested else { return }
        if isHostConnected || isWindowOpen || engine.isSessionRunning {
            idleTimer?.cancel()
            idleTimer = nil
            return
        }
        guard idleTimer == nil else { return }
        let clock = clock
        let delay = idleQuitDelay
        idleTimer = Task { @MainActor [weak self] in
            do { try await clock.sleep(for: delay) } catch { return }
            guard let self, !Task.isCancelled else { return }
            self.idleTimer = nil
            self.requestQuit()
        }
    }
}
