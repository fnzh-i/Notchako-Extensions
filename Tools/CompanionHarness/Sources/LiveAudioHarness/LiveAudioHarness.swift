import BrowserLiveAudioContract
import BrowserLiveAudioEngine
@preconcurrency import BrowserLiveAudioService
import Foundation
import HarnessSupport
import NotchakoExtensionKit
import NotchakoExtensionRuntime
import Observation

/// Runs the real `LiveAudioService` on its debug-only synthetic path: made-up
/// sound through the real analysis, a made-up track instead of the adapter,
/// preferences in memory. Prints one line per lifecycle event and exits with a
/// `HarnessExit`. With `--misbehave` it plays a companion that breaks the
/// protocol instead.
@MainActor
public final class LiveAudioHarness: LiveAudioServiceDelegate {
    public static let tool = "liveaudio-harness"
    public static let usage = """
    usage: liveaudio-harness [--background | --settings | notchako-liveaudio://background]
                             [--manifest <file>] [--idle-delay <seconds>] [--allow-host <identifier>]…
                             [--misbehave frame|schema|kind]
    The socket folder comes from NOTCHAKO_EXTENSION_IPC_DIR. Debug builds only.
    """

    public struct Options: Equatable, Sendable {
        public var common: HarnessCommonOptions
        public var fault: MisbehavingCompanion.Fault?

        public init(arguments: [String], environment: [String: String]) throws {
            let parsed = try HarnessArguments(arguments,
                                              valueFlags: HarnessCommonOptions.valueFlags.union(["--misbehave"]),
                                              switchFlags: HarnessCommonOptions.switchFlags)
            common = try HarnessCommonOptions(parsed, environment: environment,
                                              scheme: BrowserLiveAudioExtension.descriptor.urlScheme,
                                              defaultIdleDelay: 20)
            if let text = parsed.value("--misbehave") {
                guard let fault = MisbehavingCompanion.Fault(rawValue: text) else {
                    throw HarnessUsageError("--misbehave takes frame, schema or kind.")
                }
                self.fault = fault
            }
        }
    }

    private let log: HarnessLog
    private let options: Options
    private let signals = HarnessSignals()
    private var service: LiveAudioService?
    private var misbehaving: MisbehavingCompanion?
    private var quitting = false

    init(options: Options, log: HarnessLog) {
        self.options = options
        self.log = log
    }

    public static func main(arguments: [String], environment: [String: String]) -> Never {
        let log = HarnessLog(tool: tool)
        #if DEBUG
        let options: Options
        do {
            options = try Options(arguments: arguments, environment: environment)
        } catch {
            log.emit("usage-error", "message=\"\(error)\"")
            FileHandle.standardError.write(Data((usage + "\n").utf8))
            log.exit(.usage, "usage")
        }
        MainActor.assumeIsolated {
            let harness = LiveAudioHarness(options: options, log: log)
            // Kept for the life of the process, which ends through `HarnessLog.exit`.
            retained = harness
            harness.run()
        }
        dispatchMain()
        #else
        log.emit("release-build", "message=\"The harness runs in debug builds only.\"")
        log.exit(.usage, "release-build")
        #endif
    }

    private static var retained: LiveAudioHarness?

    #if DEBUG
    func run() {
        let common = options.common
        log.emit("launched", "pid=\(getpid())", "mode=\(common.launchMode.rawValue)", "idle-delay=\(common.idleDelay)")
        signals.onTermination { [weak self] name in self?.terminate(signal: name) }
        let validator = HarnessTrust.validator(allowing: common.allowedHosts)
        let socket = common.socketDirectory
            .appendingPathComponent("\(BrowserLiveAudioExtension.descriptor.socketName).sock").path

        if let fault = options.fault {
            return runMisbehaving(fault, validator: validator, socket: socket)
        }

        var configuration = LiveAudioServiceConfiguration(
            loadManifest: { [manifest = common.manifest] in try HarnessManifest.load(manifest) },
            socketDirectory: { [directory = common.socketDirectory] in directory },
            validator: validator, idleQuitDelay: common.idleDelay)
        configuration.isSynthetic = true
        let dependencies = LiveAudioServiceDependencies(
            levelMonitor: AudioLevelMonitor(hardware: SyntheticAudioHardware()),
            nowPlayingMonitor: SyntheticNowPlayingMonitor(),
            power: SteadyPower(), preferences: InMemoryPreferenceStore(), clock: MainQueueClock())
        let service = LiveAudioService(configuration: configuration, dependencies: dependencies)
        self.service = service
        service.delegate = self
        observe(service)
        service.start()
        guard service.listenProblem == nil else { return }
        log.emit("listening", "socket=\(socket)")
        if common.launchMode == .settings { log.emit("window-requested", "focus=general") }
    }

    private func runMisbehaving(_ fault: MisbehavingCompanion.Fault, validator: ExtensionSecurityValidator, socket: String) {
        let manifest: ExtensionManifest
        do { manifest = try HarnessManifest.load(options.common.manifest) } catch {
            log.emit("could-not-listen", "problem=manifest")
            log.exit(.couldNotListen, "could-not-listen")
        }
        let peer = MisbehavingCompanion(fault: fault, manifest: manifest,
                                        socketName: BrowserLiveAudioExtension.descriptor.socketName,
                                        directory: options.common.socketDirectory, validator: validator, log: log)
        misbehaving = peer
        do {
            try peer.start { [log] hostClosed in
                peer.stop()
                log.exit(.finished, hostClosed ? "host-closed" : "bad-peer-error")
            }
        } catch ExtensionSocketError.alreadyListening {
            log.emit("could-not-listen", "problem=anotherCopyIsRunning")
            log.exit(.anotherCopyRunning, "another-copy-running")
        } catch {
            log.emit("could-not-listen", "problem=socket")
            log.exit(.couldNotListen, "could-not-listen")
        }
        log.emit("listening", "socket=\(socket)", "misbehave=\(fault.rawValue)")
        // Like a real companion, it does not wait forever for a host that never comes.
        DispatchQueue.main.asyncAfter(deadline: .now() + options.common.idleDelay) { [log] in
            guard !peer.hasServed else { return }
            log.emit("quit-requested")
            peer.stop()
            log.exit(.finished, "quit")
        }
    }
    #else
    func run() {}
    #endif

    // MARK: LiveAudioServiceDelegate

    public func liveAudioService(_ service: LiveAudioService, showWindow focus: LiveAudioService.WindowFocus) {
        // No window in the harness; the line is what a test looks for.
        log.emit("window-requested", "focus=\(focus)")
    }

    public func liveAudioService(_ service: LiveAudioService, showCaptureIndicator visible: Bool) {
        log.emit("capture-indicator", "visible=\(visible)")
    }

    public func liveAudioServiceShouldQuit(_ service: LiveAudioService) {
        log.emit("quit-requested")
        quit(reason: "quit")
    }

    public func liveAudioService(_ service: LiveAudioService, couldNotListen problem: LiveAudioService.ListenProblem) {
        log.emit("could-not-listen", "problem=\(Self.name(of: problem))")
        if problem == .anotherCopyIsRunning { log.exit(.anotherCopyRunning, "another-copy-running") }
        log.exit(.couldNotListen, "could-not-listen")
    }

    // MARK: Helpers

    /// Like the app quitting: capture and now playing stop, a connected host
    /// hears goodbye `shutdown`, the socket is removed, then the process ends.
    private func quit(reason: String) {
        guard !quitting else { return }
        quitting = true
        Task { @MainActor in
            await service?.prepareToQuit()
            misbehaving?.stop()
            log.exit(.finished, reason)
        }
    }

    private func terminate(signal name: String) {
        log.emit("signal", "name=\(name)")
        quit(reason: "signal")
    }

    private static func name(of problem: LiveAudioService.ListenProblem) -> String {
        switch problem {
        case .anotherCopyIsRunning: "anotherCopyIsRunning"
        case .noSocketFolder: "noSocketFolder"
        case .manifestUnreadable: "manifestUnreadable"
        case .failed: "failed"
        }
    }

    private struct Facts: Equatable {
        var connected = false
        var capture = "stopped"
        var nowPlaying = false
        var state = ExtensionReportedState.ready
        var detail: String?
    }

    private var lastFacts = Facts()

    /// Logs the service's facts each time one changes.
    private func observe(_ service: LiveAudioService) {
        let facts = withObservationTracking {
            Facts(connected: service.isHostConnected, capture: Self.name(of: service.captureState),
                  nowPlaying: service.isFollowingNowPlaying, state: service.status.state, detail: service.status.detail)
        } onChange: { [weak self] in
            Task { @MainActor in self?.observe(service) }
        }
        defer { lastFacts = facts }
        if facts.connected != lastFacts.connected { log.emit(facts.connected ? "host-connected" : "host-gone") }
        if facts.capture != lastFacts.capture { log.emit("capture", "state=\(facts.capture)") }
        if facts.nowPlaying != lastFacts.nowPlaying { log.emit("now-playing", "following=\(facts.nowPlaying)") }
        if facts.state != lastFacts.state || facts.detail != lastFacts.detail {
            log.emit("status", "state=\(facts.state.rawValue)", "detail=\(facts.detail ?? "-")")
        }
    }

    private static func name(of state: AudioLevelMonitor.State) -> String {
        switch state {
        case .stopped: "stopped"
        case .running: "running"
        case .permissionDenied: "permissionDenied"
        case .failed: "failed"
        }
    }
}

/// Plugged in, cool, Low Power Mode off: the full level rate, always.
final class SteadyPower: PowerConditions {
    var onChange: (@MainActor () -> Void)?
    var isLowPowerModeEnabled: Bool { false }
    var thermalState: ProcessInfo.ThermalState { .nominal }
}
