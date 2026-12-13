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

/// Follows what plays in any app, browsers included, through the vendored
/// MediaRemote adapter, and sends it playback controls.
///
/// While started, one adapter process streams changes as JSON lines. If it
/// stops unexpectedly it is started again after `restartDelay`. `stop` ends it.
public final class NowPlayingMonitor: @unchecked Sendable {
    public static let defaultRestartDelay: TimeInterval = 3

    public let resources: AdapterResources?
    public var isAvailable: Bool { resources != nil }

    private let processFactory: AdapterProcessFactory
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
    private let parser = AdapterStreamParser()
    private var artworkID: String?

    /// - Parameters:
    ///   - resources: the adapter; by default looked up in the running app.
    ///   - processFactory: how processes are made (tests pass fakes).
    ///   - callbackQueue: where updates are delivered.
    public init(resources: AdapterResources? = AdapterResources.locate(),
                processFactory: @escaping AdapterProcessFactory = FoundationAdapterProcess.factory,
                callbackQueue: DispatchQueue = .main,
                restartDelay: TimeInterval = NowPlayingMonitor.defaultRestartDelay) {
        self.resources = resources
        self.processFactory = processFactory
        self.callbackQueue = callbackQueue
        self.restartDelay = restartDelay
        queue.setSpecific(key: queueKey, value: true)
    }

    deinit { process?.terminate() }

    /// Starts following. `update` gets every change on the callback queue.
    public func start(_ update: @escaping @Sendable (NowPlayingUpdate) -> Void) {
        onQueue {
            self.update = update
            wanted = true
            launch()
        }
    }

    /// Stops following and ends the adapter process.
    public func stop() {
        onQueue {
            wanted = false
            update = nil
            launchCount += 1
            process?.terminate()
            process = nil
            artworkID = nil
            parser.reset()
        }
    }

    /// Sends a playback control. Invalid commands are ignored.
    public func send(_ command: PlaybackCommand) {
        guard let resources, let arguments = AdapterCommand.arguments(for: command) else { return }
        let factory = processFactory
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

    // MARK: Adapter process

    private func launch() {
        guard wanted, process == nil, let resources else { return }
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
        }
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
