import BrowserLiveAudioContract
import BrowserLiveAudioEngine
@testable import BrowserLiveAudioService
import Foundation
import NotchakoExtensionKit
import NotchakoExtensionRuntime
import XCTest

/// Now playing, lifecycle commands, Notchako going away, and when the app quits.
@MainActor
final class ConnectionTests: XCTestCase {
    private var harness: Harness!

    override func tearDown() async throws {
        await harness?.finish()
        harness = nil
    }

    private func start(consent: Bool = true) async throws -> RawHost {
        harness = try Harness(consent: consent)
        return try await harness.connect()
    }

    private func runEverything(_ host: RawHost) async throws {
        try await host.send(AudioCaptureCommand(enabled: true))
        try await host.send(NowPlayingSubscription(enabled: true))
        await expect { self.harness.levels.isRunning && self.harness.nowPlaying.isRunning }
    }

    private func track(_ title: String, app: String = "com.apple.Safari", playing: Bool = true) -> NowPlayingInfo {
        NowPlayingInfo(title: title, artist: "Artist", album: "Album", bundleID: app, appBundleID: app,
                       playing: playing, rate: 1, duration: 200, elapsed: 10, timestamp: nil,
                       shuffleMode: nil, repeatMode: nil, supportedCommands: [0, 1, 2])
    }

    // MARK: Now playing

    func testSubscriptionStartsAndStopsTheMonitor() async throws {
        let host = try await start()
        try await host.send(NowPlayingSubscription(enabled: true))
        await expect { self.harness.nowPlaying.isRunning }
        try await host.send(NowPlayingSubscription(enabled: true))
        await settle()
        XCTAssertEqual(harness.nowPlaying.starts, 1, "asking twice starts one adapter")
        XCTAssertTrue(harness.service.isFollowingNowPlaying)

        try await host.send(NowPlayingSubscription(enabled: false))
        await expect { !self.harness.nowPlaying.isRunning }
        XCTAssertEqual(harness.nowPlaying.stops, 1)
        XCTAssertFalse(harness.service.isFollowingNowPlaying)
    }

    func testEventComesFirstThenArtworkOncePerIdentifier() async throws {
        let host = try await start()
        try await host.send(NowPlayingSubscription(enabled: true))
        await expect { self.harness.nowPlaying.isRunning }
        let first = NowPlayingArtwork(id: "art-1", data: Data(repeating: 1, count: 32))
        let second = NowPlayingArtwork(id: "art-2", data: Data(repeating: 2, count: 32))

        let topics: Set<String> = [NowPlayingEvent.topic, NowPlayingArtworkEvent.topic]
        var count: Int { host.frames.filter { topics.contains($0.topic) }.count }

        // Each step waits for what it sent, or a newer replaceable message
        // would replace it while it is still queued.
        harness.nowPlaying.deliver(NowPlayingUpdate(info: track("One"), artworkID: "art-1", artwork: first))
        await expect { count == 2 }
        // Nothing changed: nothing is sent.
        harness.nowPlaying.deliver(NowPlayingUpdate(info: track("One"), artworkID: "art-1", artwork: nil))
        // The same image again is not sent twice.
        harness.nowPlaying.deliver(NowPlayingUpdate(info: track("One"), artworkID: "art-1", artwork: first))
        harness.nowPlaying.deliver(NowPlayingUpdate(info: track("Two", playing: false), artworkID: "art-2", artwork: second))
        await expect { count == 4 }
        harness.nowPlaying.deliver(NowPlayingUpdate(info: nil, artworkID: nil, artwork: nil))

        let expected = [NowPlayingEvent.topic, NowPlayingArtworkEvent.topic, NowPlayingEvent.topic,
                        NowPlayingArtworkEvent.topic, NowPlayingEvent.topic]
        await expect { count == expected.count }
        await settle()
        XCTAssertEqual(host.frames.filter { topics.contains($0.topic) }.map(\.topic), expected)

        let events = host.decoded(NowPlayingEvent.self)
        XCTAssertEqual(events.map { $0.info?.title }, ["One", "Two", nil])
        XCTAssertEqual(events.map(\.artworkID), ["art-1", "art-2", nil])
        XCTAssertEqual(host.decoded(NowPlayingArtworkEvent.self).map(\.artworkID), ["art-1", "art-2"])
        XCTAssertNil(harness.service.playingApplication)
    }

    func testTheWindowLearnsWhichAppPlays() async throws {
        let host = try await start()
        try await host.send(NowPlayingSubscription(enabled: true))
        await expect { self.harness.nowPlaying.isRunning }
        harness.nowPlaying.deliver(NowPlayingUpdate(info: track("One", app: "com.google.Chrome"), artworkID: nil, artwork: nil))
        XCTAssertEqual(harness.service.playingApplication?.browserName, "Chrome")
        XCTAssertTrue(harness.service.isPlaying)
        harness.nowPlaying.deliver(NowPlayingUpdate(info: track("One", app: "com.spotify.client", playing: false),
                                                    artworkID: nil, artwork: nil))
        XCTAssertEqual(harness.service.playingApplication?.isBrowser, false)
        XCTAssertFalse(harness.service.isPlaying)
    }

    func testPlaybackCommandsReachTheMonitor() async throws {
        let host = try await start()
        let commands = [PlaybackCommand(action: .togglePlayPause), PlaybackCommand(action: .next),
                        PlaybackCommand(action: .seek, position: 42), PlaybackCommand(action: .shuffle, enabled: true),
                        PlaybackCommand(action: .repeatMode, mode: 3)]
        for command in commands { try await host.send(command) }
        await expect { self.harness.nowPlaying.commands == commands }
    }

    // MARK: Notchako going away

    func testLostConnectionStopsEverythingAtOnce() async throws {
        let host = try await start()
        try await runEverything(host)

        host.drop()
        await expect { !self.harness.service.isHostConnected }
        XCTAssertFalse(harness.levels.isRunning)
        XCTAssertFalse(harness.nowPlaying.isRunning)
        XCTAssertEqual(harness.service.status.state, .ready)
        XCTAssertEqual(harness.delegate.indicator.last, false)
        XCTAssertEqual(harness.delegate.quitRequests, 0, "a crash of Notchako is not a reason to quit at once")
    }

    func testAReconnectingHostStartsFromNothing() async throws {
        let first = try await start()
        try await runEverything(first)
        first.drop()
        await expect { !self.harness.service.isHostConnected }

        let second = try await RawHost.connect(to: harness.server)
        await expect { self.harness.service.isHostConnected }
        XCTAssertEqual(second.welcome.status.state, .ready)
        XCTAssertFalse(harness.levels.isRunning)
        XCTAssertFalse(harness.nowPlaying.isRunning)
    }

    func testGoodbyeBecauseNotchakoQuitsQuitsAtOnce() async throws {
        let host = try await start()
        try await runEverything(host)
        try await host.sayGoodbye(.hostQuit)
        await expect { self.harness.delegate.quitRequests == 1 }
        XCTAssertFalse(harness.levels.isRunning)
        XCTAssertFalse(harness.nowPlaying.isRunning)
    }

    func testAutomaticQuitDoesNotReportUserShutdownToReplacementHost() async throws {
        let first = try await start()
        try await runEverything(first)
        try await first.sayGoodbye(.hostQuit)
        await expect { self.harness.delegate.quitRequests == 1 }
        // A new host can reach the old listener in the brief gap before
        // automatic cleanup. It must be allowed to retry after the old app exits.
        let second = try await RawHost.connect(to: harness.server)
        await harness.service.prepareToQuit(reason: .idle)
        await expect { second.goodbye == .idle }
        XCTAssertFalse(harness.service.isListening)
        XCTAssertFalse(harness.levels.isRunning)
        XCTAssertFalse(harness.nowPlaying.isRunning)
    }

    func testGoodbyeBecauseTurnedOffQuitsUnlessTheWindowIsOpen() async throws {
        let host = try await start()
        harness.service.setWindowOpen(true)
        try await host.sayGoodbye(.disabled)
        await expect { !self.harness.service.isHostConnected }
        await settle()
        XCTAssertEqual(harness.delegate.quitRequests, 0)

        harness.service.setWindowOpen(false)
        harness.clock.advance(by: 19.9)
        XCTAssertEqual(harness.delegate.quitRequests, 0)
        harness.clock.advance(by: 0.2)
        XCTAssertEqual(harness.delegate.quitRequests, 1)
    }

    func testOtherGoodbyesWaitTheIdleDelay() async throws {
        let host = try await start()
        try await host.sayGoodbye(.idle)
        await expect { !self.harness.service.isHostConnected }
        await settle()
        XCTAssertEqual(harness.delegate.quitRequests, 0)
        harness.clock.advance(by: 20)
        XCTAssertEqual(harness.delegate.quitRequests, 1)
    }

    // MARK: Quit rules

    func testIdleQuitTwentySecondsAfterTheLastReasonToRun() async throws {
        harness = try Harness()
        harness.service.start()
        XCTAssertEqual(harness.clock.scheduledCount, 1, "started in the background with no host yet")
        harness.clock.advance(by: 10)

        // A host arriving in time cancels the wait.
        let host = try await RawHost.connect(to: harness.server)
        await expect { self.harness.service.isHostConnected }
        XCTAssertEqual(harness.clock.scheduledCount, 0, "no timer while something needs the app")
        harness.clock.advance(by: 60)
        XCTAssertEqual(harness.delegate.quitRequests, 0)

        host.drop()
        await expect { !self.harness.service.isHostConnected }
        harness.service.setWindowOpen(true)
        harness.clock.advance(by: 60)
        XCTAssertEqual(harness.delegate.quitRequests, 0, "an open window keeps it running")

        harness.service.setWindowOpen(false)
        harness.clock.advance(by: 19)
        XCTAssertEqual(harness.delegate.quitRequests, 0)
        harness.clock.advance(by: 1)
        XCTAssertEqual(harness.delegate.quitRequests, 1)
        harness.clock.advance(by: 60)
        XCTAssertEqual(harness.delegate.quitRequests, 1, "asked once")
    }

    func testUserQuitSaysGoodbyeWithShutdownAndRemovesTheSocket() async throws {
        let host = try await start()
        try await runEverything(host)
        let socket = harness.directory.appendingPathComponent("la.sock").path
        XCTAssertTrue(FileManager.default.fileExists(atPath: socket))

        await harness.service.prepareToQuit()
        await expect { host.goodbye == .shutdown }
        XCTAssertFalse(harness.levels.isRunning)
        XCTAssertFalse(harness.nowPlaying.isRunning)
        XCTAssertFalse(FileManager.default.fileExists(atPath: socket))
        XCTAssertFalse(harness.service.isListening)
        // The activity ended before the goodbye.
        let topics = host.frames.map { $0.kind == .goodbye ? "goodbye" : $0.topic }
        let end = try XCTUnwrap(topics.firstIndex(of: ExtensionActivityEnd.topic))
        XCTAssertLessThan(end, try XCTUnwrap(topics.firstIndex(of: "goodbye")))
    }

    // MARK: Lifecycle commands

    func testSuspendStopsEverythingAndResumeWaitsForNotchako() async throws {
        let host = try await start()
        try await runEverything(host)

        try await host.send(ExtensionLifecycleCommand(action: .suspend))
        await expect { host.statuses.last?.state == .suspended }
        XCTAssertFalse(harness.levels.isRunning)
        XCTAssertFalse(harness.nowPlaying.isRunning)

        try await host.send(ExtensionLifecycleCommand(action: .resume))
        await expect { host.statuses.last?.state == .ready }
        await settle()
        XCTAssertFalse(harness.levels.isRunning, "Notchako sends again what it wants")
        XCTAssertFalse(harness.nowPlaying.isRunning)

        try await runEverything(host)
        await expect { host.statuses.last?.state == .active }
    }

    func testARequestWhileSuspendedWaitsForResume() async throws {
        let host = try await start()
        try await host.send(ExtensionLifecycleCommand(action: .suspend))
        try await host.send(AudioCaptureCommand(enabled: true))
        await expect { host.statuses.last?.state == .suspended }
        await settle()
        XCTAssertTrue(harness.levels.starts.isEmpty)
        try await host.send(ExtensionLifecycleCommand(action: .resume))
        await expect { self.harness.levels.isRunning }
    }

    func testShutdownStopsEverythingSaysGoodbyeAndQuits() async throws {
        let host = try await start()
        try await runEverything(host)
        try await host.send(ExtensionLifecycleCommand(action: .shutdown))
        await expect { host.goodbye == .shutdown }
        await expect { self.harness.delegate.quitRequests == 1 }
        XCTAssertFalse(harness.levels.isRunning)
        XCTAssertFalse(harness.nowPlaying.isRunning)
    }

    func testShutdownWithTheWindowOpenKeepsTheAppRunning() async throws {
        let host = try await start()
        harness.service.setWindowOpen(true)
        try await host.send(ExtensionLifecycleCommand(action: .shutdown))
        await expect { host.goodbye == .shutdown }
        await settle()
        XCTAssertEqual(harness.delegate.quitRequests, 0)
        XCTAssertTrue(harness.service.isListening, "Notchako can connect again later")
    }

    func testOpenSettingsShowsTheWindow() async throws {
        let host = try await start()
        try await host.send(ExtensionLifecycleCommand(action: .openSettings))
        await expect { self.harness.delegate.windows == [.general] }
    }

    func testReportStatusPushesTheStatusAgain() async throws {
        let host = try await start()
        try await host.send(ExtensionLifecycleCommand(action: .reportStatus))
        await expect { host.statuses.count == 1 }
        try await host.send(ExtensionLifecycleCommand(action: .reportStatus))
        await expect { host.statuses.count == 2 }
        XCTAssertEqual(host.statuses.last, harness.service.status)
    }

    // MARK: Malformed commands

    func testAMalformedCommandIsASchemaFailure() async throws {
        let host = try await start()
        let tooManyBands = Data(#"{"enabled":true,"bandCount":99,"maximumRate":60}"#.utf8)
        try await host.send(topic: AudioCaptureCommand.topic, payload: tooManyBands)
        try await host.send(topic: PlaybackCommand.topic, payload: Data("not json".utf8))
        await settle()
        XCTAssertFalse(host.isClosed, "two failures are tolerated")
        XCTAssertTrue(harness.levels.starts.isEmpty)
        XCTAssertTrue(harness.nowPlaying.commands.isEmpty)

        // The third one ends the connection (ExtensionRuntime.violationLimit).
        try await host.send(topic: ExtensionLifecycleCommand.topic, payload: Data(#"{"action":"requestPermission"}"#.utf8))
        await expect { host.isClosed }
        await expect { !self.harness.service.isHostConnected }
        XCTAssertTrue(harness.delegate.windows.isEmpty)
    }

    func testUnknownTopicsAreIgnored() async throws {
        let host = try await start()
        try await host.send(topic: "audio.record", payload: Data("{}".utf8))
        try await host.send(topic: "nw.session", payload: Data("{}".utf8))
        try await host.send(ExtensionLifecycleCommand(action: .reportStatus))
        await expect { host.statuses.count == 1 }
        XCTAssertFalse(host.isClosed)
    }

    // MARK: Listening

    func testASecondCopyFindsTheSocketTakenAndIsToldOnce() async throws {
        harness = try Harness()
        harness.service.start()
        let second = try Harness(directory: harness.directory)
        second.service.start()
        second.service.start()
        XCTAssertEqual(second.delegate.problems, [.anotherCopyIsRunning])
        XCTAssertFalse(second.service.isListening)
        await second.service.prepareToQuit()
        XCTAssertTrue(FileManager.default.fileExists(atPath: harness.directory.appendingPathComponent("la.sock").path),
                      "the copy that quits leaves the other one's socket alone")
    }

    func testAMissingSocketFolderIsReportedOnceAndTheAppQuitsWhenIdle() async throws {
        harness = try Harness(socketDirectory: { throw ExtensionError.unavailable("No App Group.") })
        harness.service.start()
        guard case .noSocketFolder? = harness.delegate.problems.first else {
            return XCTFail("expected noSocketFolder, got \(harness.delegate.problems)")
        }
        XCTAssertEqual(harness.delegate.problems.count, 1)
        XCTAssertNil(harness.service.companionServer)
        harness.clock.advance(by: 20)
        XCTAssertEqual(harness.delegate.quitRequests, 1)
        XCTAssertEqual(harness.clock.scheduledCount, 0, "no retry loop")
    }
}
