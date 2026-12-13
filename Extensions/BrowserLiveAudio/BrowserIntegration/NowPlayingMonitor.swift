import BrowserLiveAudioContract
import Foundation
import os

/// One change in what is playing.
public struct NowPlayingUpdate: Equatable, Sendable {
    /// Nil when nothing plays.
    public var info: NowPlayingInfo?
    /// The current artwork, or nil when there is none.
    public var artworkID: String?
    /// Present only when the artwork changed to a new image; send it once.
    public var artwork: NowPlayingArtwork?

    public init(info: NowPlayingInfo?, artworkID: String?, artwork: NowPlayingArtwork?) {
        self.info = info
        self.artworkID = artworkID
        self.artwork = artwork
    }

    public var snapshot: NowPlayingSnapshot? { info?.snapshot }
    public var application: PlayingApplication? { info?.application }
    public var event: NowPlayingEvent { NowPlayingEvent(info: snapshot, artworkID: artworkID) }
}

/// Why the adapter is not running although it was asked to.
public enum NowPlayingProblem: Equatable, Sendable {
    /// The app's own signature check failed, so the helper was not started.
    case untrustedApp(OSStatus)
    /// The helper process could not be started.
    case helperDidNotStart
}

/// Follows what plays in any app, browsers included, through the vendored
/// MediaRemote adapter, and sends it playback controls.
///
/// While started, one adapter process streams changes as JSON lines. If it
/// stops unexpectedly it is started again after `restartDelay`. `stop` ends it.
///
/// Before every start of the helper the app's own signature is checked
/// (`AdapterIntegrityChecking`), and the helper gets a fixed minimal
/// environment (`AdapterLaunch.minimalEnvironment`). If the check fails the
/// helper does not run and the problem is reported instead.
public final class NowPlayingMonitor: @unchecked Sendable {
    public static let defaultRestartDelay: TimeInterval = 3

    public let resources: AdapterResources?
    public var isAvailable: Bool { resources != nil }

    private let processFactory: AdapterProcessFactory
    private let integrity: AdapterIntegrityChecking
    private let callbackQueue: DispatchQueue
    private let restartDelay: TimeInterval
    private let queue = DispatchQueue(label: "notchako.nowplaying")
    private let queueKey = DispatchSpecificKey<Bool>()
    private let log = Logger(subsystem: "dev.fnsh.notchako.audio", category: "nowplaying")

    // Owned by `queue`.
    private var process: AdapterProcess?
    private var wanted = false
    private var launchCount = 0
    private var update: (@Sendable (NowPlayingUpdate) -> Void)?
    private var problem: (@Sendable (NowPlayingProblem) -> Void)?
    private var reportedUnsignedBuild = false
    private let parser = AdapterStreamParser()
    private var artworkID: String?

    /// - Parameters:
    ///   - resources: the adapter; by default looked up in the running app.
    ///   - processFactory: how processes are made (tests pass fakes).
    ///   - integrity: checks the app before each start of the helper (tests pass fakes).
    ///   - callbackQueue: where updates are delivered.
    public init(resources: AdapterResources? = AdapterResources.locate(),
                processFactory: @escaping AdapterProcessFactory = FoundationAdapterProcess.factory,
                integrity: AdapterIntegrityChecking = BundleSignatureCheck(),
                callbackQueue: DispatchQueue = .main,
                restartDelay: TimeInterval = NowPlayingMonitor.defaultRestartDelay) {
        self.resources = resources
        self.processFactory = processFactory
        self.integrity = integrity
        self.callbackQueue = callbackQueue
        self.restartDelay = restartDelay
        queue.setSpecific(key: queueKey, value: true)
    }

    deinit { process?.terminate() }

    /// Starts following. `update` gets every change on the callback queue, and
    /// `problem` hears when the helper could not be started.
    public func start(_ update: @escaping @Sendable (NowPlayingUpdate) -> Void,
                      problem: @escaping @Sendable (NowPlayingProblem) -> Void = { _ in }) {
        onQueue {
            self.update = update
            self.problem = problem
            wanted = true
            launch()
        }
    }

    /// Stops following and ends the adapter process.
    public func stop() {
        onQueue {
            wanted = false
            update = nil
            problem = nil
            launchCount += 1
            process?.terminate()
            process = nil
            artworkID = nil
            parser.reset()
        }
    }

    /// Sends a playback control. Invalid commands are ignored, and nothing
    /// runs when the app's signature check fails.
    public func send(_ command: PlaybackCommand) {
        guard let resources, let arguments = AdapterCommand.arguments(for: command) else { return }
        let factory = processFactory
        queue.async { [self] in
            if let refused = checkIntegrity() {
                report(refused)
                return
            }
            DispatchQueue.global(qos: .userInitiated).async {
                let p = factory(AdapterLaunch(executableURL: AdapterResources.perl,
                                              arguments: [resources.script.path, resources.framework.path] + arguments))
                do {
                    try p.run()
                    p.waitUntilExit()
                } catch {
                    Logger(subsystem: "dev.fnsh.notchako.audio", category: "nowplaying")
                        .error("Playback command did not run")
                }
            }
        }
    }

    // MARK: Adapter process

    private func launch() {
        guard wanted, process == nil, let resources else { return }
        if let refused = checkIntegrity() {
            // Trying again would not help: the app stays as it is until it is replaced.
            report(refused)
            return
        }
        launchCount += 1
        let launch = launchCount
        parser.reset()
        artworkID = nil
        let p = processFactory(AdapterLaunch(
            executableURL: AdapterResources.perl,
            arguments: [resources.script.path, resources.framework.path] + AdapterCommand.streamArguments,
            output: { [weak self] data in
                guard !data.isEmpty else { return }
                self?.queue.async { self?.received(data, launch: launch) }
            },
            termination: { [weak self] in
                self?.queue.async { self?.processEnded(launch: launch) }
            }))
        do {
            try p.run()
            process = p
        } catch {
            log.error("Now playing adapter did not start")
            process = nil
            report(.helperDidNotStart)
        }
    }

    /// Nil when the helper may run.
    private func checkIntegrity() -> NowPlayingProblem? {
        switch integrity.check() {
        case .valid:
            return nil
        case .unsignedDevelopmentBuild:
            if !reportedUnsignedBuild {
                reportedUnsignedBuild = true
                log.notice("Development build without a bundle signature: the signature check before the adapter is skipped")
            }
            return nil
        case .invalid(let status):
            log.error("The app's signature check failed (\(status, privacy: .public)); the now playing adapter was not started")
            return .untrustedApp(status)
        }
    }

    private func report(_ value: NowPlayingProblem) {
        guard let problem else { return }
        callbackQueue.async { problem(value) }
    }

    private func received(_ data: Data, launch: Int) {
        guard wanted, launch == launchCount else { return }
        for change in parser.feed(data) {
            var artwork: NowPlayingArtwork?
            if change.artworkChanged {
                artwork = change.artworkData.flatMap { ArtworkEncoder.artwork(from: $0) }
                artworkID = artwork?.id
            }
            deliver(NowPlayingUpdate(info: change.info, artworkID: artworkID, artwork: artwork))
        }
    }

    private func processEnded(launch: Int) {
        guard launch == launchCount else { return }
        process = nil
        guard wanted else { return }
        // The helper stopped unexpectedly: try again shortly.
        log.notice("Now playing adapter ended; restarting")
        queue.asyncAfter(deadline: .now() + restartDelay) { [weak self] in
            guard let self, self.launchCount == launch else { return }
            self.launch()
        }
    }

    private func deliver(_ value: NowPlayingUpdate) {
        guard let update else { return }
        callbackQueue.async { update(value) }
    }

    private func onQueue(_ work: () -> Void) {
        if DispatchQueue.getSpecific(key: queueKey) == true { work() } else { queue.sync(execute: work) }
    }
}
