import Foundation
import HarnessSupport
import NotchakoExtensionKit
import NotchakoExtensionRuntime
import NotchWhoContract
import NotchWhoService
import Observation

/// Runs the real `NotchWhoService` with a scripted engine and a fixed camera
/// answer. Prints one line per lifecycle event and exits with a `HarnessExit`.
@MainActor
public final class NotchWhoHarness: NotchWhoServiceDelegate {
    public static let tool = "notchwho-harness"
    public static let usage = """
    usage: notchwho-harness [--background | --settings | notchako-notchwho://background]
                            [--manifest <file>] [--idle-delay <seconds>] [--allow-host <identifier>]…
                            [--script <phase,phase,…>] [--phase-interval <seconds>] [--result-hold <seconds>]
                            [--camera granted|denied|restricted|notDetermined]
    The socket folder comes from NOTCHAKO_EXTENSION_IPC_DIR. Debug builds only.
    """

    /// `NotchWhoService.idleQuitDelay`, readable off the main actor.
    public nonisolated static let appIdleDelay: TimeInterval = 20

    /// Everything the command line can say.
    public struct Options: Equatable, Sendable {
        public var common: HarnessCommonOptions
        public var script: [NotchWhoPhase]
        public var interval: TimeInterval
        public var resultHold: TimeInterval
        public var camera: ExtensionPermissionStatus

        public init(arguments: [String], environment: [String: String]) throws {
            let parsed = try HarnessArguments(
                arguments,
                valueFlags: HarnessCommonOptions.valueFlags.union(["--script", "--phase-interval", "--result-hold", "--camera"]),
                switchFlags: HarnessCommonOptions.switchFlags)
            common = try HarnessCommonOptions(parsed, environment: environment, scheme: NotchWhoExtension.descriptor.urlScheme,
                                              defaultIdleDelay: NotchWhoHarness.appIdleDelay)
            if let text = parsed.value("--script") {
                guard let script = NotchWhoPhase.script(text) else {
                    throw HarnessUsageError("--script takes phase names separated by commas, without idle.")
                }
                self.script = script
            } else {
                script = ScriptedEngine.defaultScript
            }
            interval = try parsed.seconds("--phase-interval", default: 0.3, range: 0.01...60)
            resultHold = try parsed.seconds("--result-hold", default: 0.5, range: 0...60)
            let cameraText = parsed.value("--camera") ?? "granted"
            guard let camera = ExtensionPermissionStatus(rawValue: cameraText), camera != .unknown else {
                throw HarnessUsageError("--camera takes granted, denied, restricted or notDetermined.")
            }
            self.camera = camera
        }
    }

    private let log: HarnessLog
    private let options: Options
    private let engine: ScriptedEngine
    private let service: NotchWhoService
    private let signals = HarnessSignals()
    private var quitting = false

    #if DEBUG
    public init(options: Options, log: HarnessLog) {
        self.options = options
        self.log = log
        engine = ScriptedEngine(script: options.script, interval: options.interval, resultHold: options.resultHold)
        let manifest = options.common.manifest
        let directory = options.common.socketDirectory
        service = NotchWhoService(
            engine: engine,
            camera: FixedCameraAuthorization(options.camera, onRequest: { log.emit("camera-requested") }),
            manifest: { try HarnessManifest.load(manifest) },
            validator: HarnessTrust.validator(allowing: options.common.allowedHosts),
            socketDirectory: { _ in directory },
            idleQuitDelay: options.common.idleDelay)
    }
    #endif

    /// Parses the command line, starts listening and never returns: the
    /// process ends through `HarnessLog.exit`.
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
            let harness = NotchWhoHarness(options: options, log: log)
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

    private static var retained: NotchWhoHarness?

    func run() {
        log.emit("launched", "pid=\(getpid())", "mode=\(options.common.launchMode.rawValue)",
                 "idle-delay=\(options.common.idleDelay)")
        signals.onTermination { [weak self] name in self?.terminate(signal: name) }
        engine.onNote = { [log] note in log.emit(note) }
        service.delegate = self
        observeService()
        service.start()
        guard service.listenProblem == nil else { return }
        let socket = options.common.socketDirectory
            .appendingPathComponent("\(NotchWhoExtension.descriptor.socketName).sock").path
        log.emit("listening", "socket=\(socket)")
        if options.common.launchMode == .settings { log.emit("window-requested", "screen=settings") }
    }

    /// The quit delay the service was given (`--idle-delay`).
    var serviceIdleQuitDelay: TimeInterval { service.idleQuitDelay }

    // MARK: NotchWhoServiceDelegate

    public func notchWhoService(_ service: NotchWhoService, show screen: NotchWhoWindowScreen) {
        // No window in the harness; the line is what a test looks for.
        log.emit("window-requested", "screen=\(screen)")
    }

    public func notchWhoServiceShouldQuit(_ service: NotchWhoService) {
        log.emit("quit-requested")
        quit(reason: "quit")
    }

    public func notchWhoService(_ service: NotchWhoService, couldNotListen problem: NotchWhoListenProblem) {
        log.emit("could-not-listen", "problem=\(problem)")
        if problem == .anotherCopyRunning {
            log.exit(.anotherCopyRunning, "another-copy-running")
        }
        log.exit(.couldNotListen, "could-not-listen")
    }

    // MARK: Helpers

    /// Like the app quitting: the service stops (goodbye `shutdown` if a host
    /// is still connected, socket removed), then the process ends.
    private func quit(reason: String) {
        guard !quitting else { return }
        quitting = true
        Task { @MainActor in
            await service.stop()
            log.exit(.finished, reason)
        }
    }

    private func terminate(signal name: String) {
        log.emit("signal", "name=\(name)")
        quit(reason: "signal")
    }

    private struct Facts: Equatable {
        var connected: Bool
        var suspended: Bool
        var cameraBusy: Bool
    }

    private var lastFacts = Facts(connected: false, suspended: false, cameraBusy: false)

    /// Logs the service's connection facts each time one changes.
    private func observeService() {
        let facts = withObservationTracking {
            Facts(connected: service.isHostConnected, suspended: service.isSuspended, cameraBusy: service.hostCameraBusy)
        } onChange: { [weak self] in
            Task { @MainActor in self?.observeService() }
        }
        defer { lastFacts = facts }
        if facts.connected != lastFacts.connected { log.emit(facts.connected ? "host-connected" : "host-gone") }
        if facts.suspended != lastFacts.suspended { log.emit(facts.suspended ? "suspended" : "resumed") }
        if facts.cameraBusy != lastFacts.cameraBusy { log.emit("host-camera", "busy=\(facts.cameraBusy)") }
    }
}
