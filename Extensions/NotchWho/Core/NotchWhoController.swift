import AVFoundation
import Foundation
import NotchWhoContract
import Observation

/// The one way into the NotchWho engine. Disabled, or enabled but idle, it holds no camera,
/// models, lifecycle monitors or timers. Each explicit action (test, setup, camera check) runs
/// one bounded session and releases everything when it ends, is cancelled, or the Mac sleeps.
///
/// A recognition result is in-app and informational. It never unlocks macOS, never
/// authorizes anything at the OS level, and is never presented as Face ID.
@Observable
@MainActor
public final class NotchWhoController {
    public private(set) var enabled: Bool
    public private(set) var phase: NotchWhoPhase = .idle {
        didSet { if phase != oldValue { onPhaseChange?(phase) } }
    }
    public private(set) var enrollmentStep: EnrollmentStep = .notStarted
    public private(set) var enrollmentProgress: EnrollmentProgress
    public private(set) var hasProfile: Bool
    /// Licensed, validated recognition + liveness models with a matching calibration.
    public private(set) var modelsReady = false
    public private(set) var modelStatus = String(localized: "Checking installed face models…")
    public var performanceMode: RecognitionPerformanceMode {
        didSet { store.set(performanceMode.rawValue, forKey: Keys.performanceMode) }
    }
    /// macOS offers no public way to tell a woken, still-locked session from an unlocked
    /// one, and NotchWho must never act on the lock screen, so this stays unsupported.
    public var verifyOnWakeSupported: Bool { false }
    /// Persisted preference; ignored while unsupported.
    public var verifyOnWake: Bool {
        didSet { store.set(verifyOnWake, forKey: Keys.verifyOnWake) }
    }
    public private(set) var cameraCheckSummary = String(localized: "Camera checks look at lighting and positioning only. They never identify anyone.")
    /// Non-nil only while an enrollment stage has the camera running.
    public private(set) var enrollmentPreviewSession: AVCaptureSession?
    @ObservationIgnored public var onPhaseChange: ((NotchWhoPhase) -> Void)?
    /// Notchako's mirror uses the same built-in camera. Return false while Notchako says it
    /// has the camera. Checked before every start.
    @ObservationIgnored public var captureIsAllowed: @MainActor () -> Bool = { true }

    // MARK: Camera check state (`checkCamera`); never drives recognition phases

    public private(set) var state: NotchWhoState = .idle
    public private(set) var observationCount = 0

    /// True while any session, prompt or camera stop is in flight.
    public var isBusy: Bool {
        engine != nil || capture != nil || authenticationPending || enrollment.isRunning
    }

    /// True while the camera setup check runs (it drives `state`, not `phase`).
    public var isCheckingCamera: Bool { capture != nil }

    // MARK: Internals

    private enum Keys {
        static let enabled = "notchWho.enabled"
        static let performanceMode = "notchWho.performanceMode"
        static let verifyOnWake = "notchWho.verifyOnWake"
    }

    @ObservationIgnored private let store: UserDefaults
    @ObservationIgnored private let configuration: NotchWhoConfiguration
    @ObservationIgnored private let dependencies: NotchWhoDependencies
    @ObservationIgnored private let enrollment: EnrollmentManager
    /// Observed (like `authenticationPending`), so `isBusy` changes reach observers.
    private var engine: NotchWhoEngine?
    /// Observed, so `isCheckingCamera` updates the Settings buttons.
    private var capture: QualityCapture?
    @ObservationIgnored private var coordinator: SessionCoordinator?
    @ObservationIgnored private var stops: [Task<Void, Never>] = []
    @ObservationIgnored private var generation = UUID()
    @ObservationIgnored private var limiter = AttemptLimiter()
    @ObservationIgnored private var lastCaptureUpdate = 0
    private var authenticationPending = false
    /// The vault delete, cancelled by `cancel()` so a late approval deletes nothing.
    @ObservationIgnored private var deleting: Task<Void, Error>?

    /// Where licensed models are installed. See Models/README.md.
    public nonisolated static var modelsDirectory: URL { InstalledModelCatalog.defaultDirectory }

    /// Preferences live in NotchWho's own defaults, never in Notchako's.
    public convenience init(store: UserDefaults = .standard) {
        self.init(store: store, configuration: .standard, dependencies: .live())
    }

    /// Test seam: fakes are injected here only; there is no public way to swap providers.
    init(store: UserDefaults, configuration: NotchWhoConfiguration, dependencies: NotchWhoDependencies,
         loadModelStatus: Bool = true) {
        self.store = store
        self.configuration = configuration
        self.dependencies = dependencies
        enrollment = EnrollmentManager(configuration: configuration, dependencies: dependencies)
        enabled = store.bool(forKey: Keys.enabled)
        performanceMode = store.string(forKey: Keys.performanceMode).flatMap(RecognitionPerformanceMode.init) ?? .balanced
        verifyOnWake = store.bool(forKey: Keys.verifyOnWake)
        hasProfile = dependencies.vault.hasProfile
        enrollmentProgress = EnrollmentProgress(accepted: 0, target: configuration.enrollmentTarget)
        enrollment.onStep = { [weak self] in self?.enrollmentStep = $0 }
        enrollment.onProgress = { [weak self] in self?.enrollmentProgress = $0 }
        enrollment.onPreview = { [weak self] in self?.enrollmentPreviewSession = $0 }
        enrollment.onPhase = { [weak self] in self?.phase = $0 }
        // One-shot manifest read, off the main thread, only when NotchWho is on. Settings
        // refreshes on appear; a disabled NotchWho does no work at launch.
        if loadModelStatus, enabled { Task { [weak self] in await self?.refreshModelStatus() } }
    }

    var hasActiveResources: Bool {
        isBusy || !stops.isEmpty || coordinator?.isInstalled == true || enrollment.hasActiveResources
            || enrollmentPreviewSession != nil
    }

    // MARK: - Enable / disable

    public func setEnabled(_ on: Bool) async {
        if !on {
            enabled = false
            store.set(false, forKey: Keys.enabled)
            await stopAndWait()
            return
        }
        guard !enabled, !authenticationPending else { return }
        await stopAndWait()
        let token = generation
        authenticationPending = true
        installCoordinator()
        defer { if token == generation { authenticationPending = false; removeCoordinator() } }
        do {
            try await dependencies.authenticate(String(localized: "Enable experimental NotchWho face recognition."))
            guard token == generation else { return }
            enabled = true
            store.set(true, forKey: Keys.enabled)
            cameraCheckSummary = String(localized: "Enabled. The camera stays off until you start a check, setup or test.")
        } catch {
            guard token == generation else { return }
            state = .manualAuthenticationRequired
            cameraCheckSummary = String(localized: "NotchWho remains disabled because native authentication did not complete.")
        }
    }

    // MARK: - Recognition

    /// One verification session. Never starts the camera without ready models and a profile.
    public func testRecognition() async {
        guard enabled, !isBusy else { return }
        await stopAndWait()
        let token = generation
        let catalog = await refreshModels()
        guard token == generation, enabled, !isBusy else { return }
        hasProfile = dependencies.vault.hasProfile
        guard catalog.isReady, let calibration = catalog.calibration, hasProfile else {
            phase = .authenticationFallback
            return
        }
        let template: BiometricTemplate
        do {
            guard let loaded = try dependencies.vault.load(), loaded.isBound(to: calibration) else {
                // Made with different models: recalibration is required, the camera stays off.
                phase = .authenticationFallback
                return
            }
            template = loaded
        } catch {
            phase = .authenticationFallback
            return
        }
        guard limiter.begin(at: ProcessInfo.processInfo.systemUptime) else {
            phase = .authenticationFallback
            return
        }
        guard cameraOwnershipIsAvailable() else { return }
        phase = .initializing
        guard installCoordinator() else {
            phase = .cameraUnavailable
            return
        }
        let allowed = await dependencies.cameraPermission()
        guard token == generation, enabled else { return }
        guard allowed, cameraOwnershipIsAvailable() else {
            removeCoordinator()
            phase = .cameraUnavailable
            return
        }
        let mode = performanceMode
        let worker = NotchWhoEngine(configuration: configuration, template: template, catalog: catalog,
                                    maxRetries: configuration.maxAutomaticRetries,
                                    source: dependencies.makeFrameSource(mode), analyzer: dependencies.makeAnalyzer(),
                                    gate: FrameProcessor(mode: mode, conditions: dependencies.frameConditions),
                                    makeChallenge: dependencies.makeChallenge, makePolicy: dependencies.makePolicy)
        engine = worker
        worker.start(onPhase: { phase in
            DispatchQueue.main.async { MainActor.assumeIsolated { [weak self] in
                guard let self, token == generation else { return }
                self.phase = phase
            } }
        }, onFinish: { outcome in
            DispatchQueue.main.async { MainActor.assumeIsolated { [weak self] in
                guard let self, token == generation, engine === worker else { return }
                engine = nil
                removeCoordinator()
                let now = ProcessInfo.processInfo.systemUptime
                switch outcome {
                case .matched:
                    limiter.succeeded()
                    phase = .idle   // the welcome hold has already played
                case .fallback: limiter.failed(at: now)
                case .timeout, .poorLighting, .cameraUnavailable: break
                }
            } }
        })
    }

    // MARK: - Enrollment

    /// First setup and recalibration. Replacing an existing profile also needs native auth.
    public func startEnrollment() async {
        guard enabled, !isBusy else { return }
        await stopAndWait()
        let token = generation
        enrollmentProgress = EnrollmentProgress(accepted: 0, target: configuration.enrollmentTarget)
        enrollmentStep = .notStarted
        let catalog = await refreshModels()
        guard token == generation, enabled, !isBusy else { return }
        // Fails closed before any prompt, monitor or camera.
        guard catalog.isReady else {
            enrollmentStep = .failed(catalog.statusMessage)
            return
        }
        guard captureIsAllowed() else {
            enrollmentStep = .failed(String(localized: "Close Notchako's mirror before setting up NotchWho."))
            return
        }
        guard installCoordinator() else {
            enrollmentStep = .failed(String(localized: "Setup is paused while the Mac is too warm."))
            return
        }
        hasProfile = dependencies.vault.hasProfile
        let result = await enrollment.run(catalog: catalog, replacing: hasProfile,
                                          captureIsAllowed: { [weak self] in self?.captureIsAllowed() ?? false })
        guard token == generation else { return }
        removeCoordinator()
        hasProfile = dependencies.vault.hasProfile
        if case .completed = result { hasProfile = true }
    }

    public func cancelEnrollment() {
        guard enrollment.isRunning else { return }
        cancel()
    }

    /// Available without models, camera or being enabled. The vault asks for native auth.
    public func deleteProfile() async {
        guard !authenticationPending else { return }
        await stopAndWait()
        let token = generation
        authenticationPending = true
        defer { if token == generation { authenticationPending = false } }
        let vault = dependencies.vault
        let operation = Task { try await vault.delete(reason: String(localized: "Delete your NotchWho face profile.")) }
        deleting = operation
        defer { if token == generation { deleting = nil } }
        do {
            try await operation.value
        } catch {
            guard token == generation else { return }
        }
        hasProfile = dependencies.vault.hasProfile
        if !hasProfile { enrollmentStep = .notStarted }
    }

    // MARK: - Camera check (lighting / positioning only, never identity)

    public func checkCamera(consent: Bool) async {
        guard enabled, consent, !isBusy else { return }
        guard cameraOwnershipIsAvailable() else { return }
        guard limiter.begin(at: ProcessInfo.processInfo.systemUptime) else {
            cameraCheckSummary = String(localized: "Wait briefly before another check. Repeated failures pause checks for 30 seconds.")
            return
        }
        await stopAndWait()
        let token = generation
        guard enabled, !isBusy, cameraOwnershipIsAvailable() else { return }
        state = .initializing
        cameraCheckSummary = String(localized: "Requesting access to the built-in camera. No image will be stored.")
        observationCount = 0
        lastCaptureUpdate = 0
        guard installCoordinator() else {
            state = .cameraUnavailable
            cameraCheckSummary = String(localized: "The camera check is paused while the Mac is too warm.")
            return
        }
        let allowed = await dependencies.cameraPermission()
        guard token == generation, enabled else { return }
        guard cameraOwnershipIsAvailable() else { return removeCoordinator() }
        guard allowed else {
            removeCoordinator()
            state = .permissionDenied
            cameraCheckSummary = String(localized: "Camera permission was not granted. No camera was initialized.")
            return
        }
        let worker = QualityCapture()
        capture = worker
        worker.start { [weak self] update in
            Task { @MainActor [weak self] in
                guard let self, token == generation, update.sequence > lastCaptureUpdate else { return }
                lastCaptureUpdate = update.sequence
                observationCount = update.observations
                cameraCheckSummary = update.summary
                if update.finished {
                    capture = nil
                    removeCoordinator()
                    if update.state == .qualityReady { limiter.succeeded() }
                    else { limiter.failed(at: ProcessInfo.processInfo.systemUptime) }
                }
                state = update.state
            }
        }
    }

    // MARK: - Native authentication

    /// Kept separate from any camera result. Never unlocks the macOS session.
    public func authenticateNatively() async {
        guard enabled, !authenticationPending else { return }
        await stopAndWait()
        let token = generation
        authenticationPending = true
        installCoordinator()
        defer { if token == generation { authenticationPending = false; removeCoordinator() } }
        do {
            try await dependencies.authenticate(String(localized: "Authenticate with macOS. NotchWho cannot unlock your Mac."))
            guard token == generation, enabled else { return }
            state = .nativelyAuthenticated
            cameraCheckSummary = String(localized: "macOS authenticated this app operation. Face identity and session unlock were not verified.")
        } catch {
            guard token == generation else { return }
            state = .manualAuthenticationRequired
            cameraCheckSummary = String(localized: "Native authentication did not complete.")
        }
    }

    // MARK: - Cancellation and camera handoff

    /// Invalidates every outstanding prompt, frame and callback; stops every camera.
    public func cancel() {
        generation = UUID()
        if authenticationPending || enrollment.isRunning { dependencies.cancelAuthentication() }
        authenticationPending = false
        deleting?.cancel()
        deleting = nil
        if let engine { track(engine.stop) }
        engine = nil
        if let capture { track { capture.stop(completion: $0) } }
        capture = nil
        if enrollment.isRunning {
            enrollment.cancel()
            enrollmentStep = .cancelled
        }
        enrollmentPreviewSession = nil
        removeCoordinator()
        phase = .idle
        state = .idle
    }

    /// Cancels everything and returns once every camera has actually stopped. Use it when
    /// another camera client (Notchako's mirror) needs the camera.
    public func stopAndWait() async {
        cancel()
        while !stops.isEmpty {
            let pending = stops
            stops.removeAll()
            for task in pending { await task.value }
        }
        await enrollment.waitForStops()
    }

    /// Re-reads the installed model manifest for Settings. No camera, prompt or inference.
    public func refreshModelStatus() async { _ = await refreshModels() }

    // MARK: - Helpers

    /// Builds a fresh catalog off the main thread (it may hash model files).
    @discardableResult
    func refreshModels() async -> any ModelCatalog {
        let make = dependencies.makeCatalog
        let (catalog, ready, status) = await Task.detached(priority: .userInitiated) { () -> (any ModelCatalog, Bool, String) in
            let catalog = make()
            return (catalog, catalog.isReady, catalog.statusMessage)
        }.value
        modelsReady = ready
        modelStatus = status
        return catalog
    }

    private func cameraOwnershipIsAvailable() -> Bool {
        guard captureIsAllowed() else {
            state = .cameraUnavailable
            phase = .cameraUnavailable
            cameraCheckSummary = String(localized: "Close Notchako's mirror before NotchWho uses the camera.")
            return false
        }
        return true
    }

    @discardableResult
    private func installCoordinator() -> Bool {
        let coordinator = coordinator ?? dependencies.makeCoordinator()
        self.coordinator = coordinator
        return coordinator.install { [weak self] _ in self?.cancel() }
    }

    private func removeCoordinator() {
        coordinator?.remove()
    }

    private func track(_ stop: (@escaping @Sendable () -> Void) -> Void) {
        let (stream, done) = AsyncStream<Void>.makeStream()
        stop { done.finish() }
        stops.append(Task { for await _ in stream {} })
    }
}
