#if DEBUG
import BrowserLiveAudioContract
import BrowserLiveAudioEngine
import Foundation
import os

/// Debug builds only: one fixed, made-up track instead of the adapter, so an
/// end-to-end check sees now-playing data without starting any process.
/// Play/pause toggles it; the other controls are accepted and ignored.
public final class SyntheticNowPlayingMonitor: NowPlayingMonitoring, @unchecked Sendable {
    public static let track = NowPlayingInfo(
        title: "Synthetic Song", artist: "Notchako Test Band", album: "Made-up Album",
        bundleID: "com.apple.WebKit.GPU", appBundleID: "com.apple.Safari",
        playing: true, rate: 1, duration: 180, elapsed: 0, timestamp: nil,
        shuffleMode: nil, repeatMode: nil, supportedCommands: [0, 1, 2, 4, 5])

    private struct State {
        var update: (@Sendable (NowPlayingUpdate) -> Void)?
        var info = SyntheticNowPlayingMonitor.track
    }

    private let state = OSAllocatedUnfairLock(uncheckedState: State())
    private let callbackQueue: DispatchQueue

    public init(callbackQueue: DispatchQueue = .main) {
        self.callbackQueue = callbackQueue
    }

    public var isAvailable: Bool { true }

    public func start(_ update: @escaping @Sendable (NowPlayingUpdate) -> Void,
                      problem: @escaping @Sendable (NowPlayingProblem) -> Void = { _ in }) {
        let info = state.withLock { state -> NowPlayingInfo in
            state.update = update
            state.info.timestamp = Date()
            return state.info
        }
        deliver(info)
    }

    public func stop() {
        state.withLock { $0.update = nil }
    }

    public func send(_ command: PlaybackCommand) {
        guard command.action == .togglePlayPause else { return }
        let info = state.withLock { state -> NowPlayingInfo? in
            guard state.update != nil else { return nil }
            state.info.playing.toggle()
            state.info.timestamp = Date()
            return state.info
        }
        if let info { deliver(info) }
    }

    private func deliver(_ info: NowPlayingInfo) {
        guard let update = state.withLock({ $0.update }) else { return }
        callbackQueue.async { update(NowPlayingUpdate(info: info, artworkID: nil, artwork: nil)) }
    }
}
#endif
