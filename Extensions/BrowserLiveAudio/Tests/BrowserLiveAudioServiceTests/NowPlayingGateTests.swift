import BrowserLiveAudioContract
import BrowserLiveAudioEngine
@testable import BrowserLiveAudioService
import Foundation
import NotchakoExtensionKit
import NotchakoExtensionRuntime
import XCTest

/// The adapter runs only while a connected Direct host has asked for now
/// playing, never for the App Store edition, and not after a failed check.
@MainActor
final class NowPlayingGateTests: XCTestCase {
    private var harness: Harness!

    override func tearDown() async throws {
        await harness?.finish()
        harness = nil
    }

    // MARK: Who may ask

    func testOnlyTheAppStoreIdentifierIsRefused() {
        XCTAssertEqual(LiveAudioService.appStoreHostIdentifier, "dev.fnsh.notchako")
        XCTAssertTrue(NotchakoHost.bundleIdentifiers.contains(LiveAudioService.appStoreHostIdentifier))
        XCTAssertTrue(LiveAudioService.mayUseNowPlaying(announced: directHost, signed: directHost))
        XCTAssertTrue(LiveAudioService.mayUseNowPlaying(announced: directHost, signed: nil))
        XCTAssertFalse(LiveAudioService.mayUseNowPlaying(announced: appStoreHost, signed: appStoreHost))
        // Either name is enough to refuse.
        XCTAssertFalse(LiveAudioService.mayUseNowPlaying(announced: appStoreHost, signed: directHost))
        XCTAssertFalse(LiveAudioService.mayUseNowPlaying(announced: directHost, signed: appStoreHost))
    }

    func testTheAppStoreEditionGetsLevelsButNeverTheAdapter() async throws {
        harness = try Harness(hostIdentifier: appStoreHost)
        let host = try await harness.connect()
        try await host.send(AudioCaptureCommand(enabled: true))
        try await host.send(NowPlayingSubscription(enabled: true))
        try await host.send(PlaybackCommand(action: .togglePlayPause))
        await expect { self.harness.levels.isRunning }
        await settle()
        XCTAssertEqual(harness.nowPlaying.starts, 0)
        XCTAssertTrue(harness.nowPlaying.commands.isEmpty)
        XCTAssertFalse(harness.service.isFollowingNowPlaying)
        XCTAssertEqual(harness.service.status.state, .active)
    }

    // MARK: When it runs

    func testConnectingOrCapturingAloneNeverStartsTheAdapter() async throws {
        harness = try Harness()
        harness.service.start()
        await settle()
        XCTAssertEqual(harness.nowPlaying.starts, 0, "listening starts nothing")
        let host = try await harness.connect()
        await settle()
        XCTAssertEqual(harness.nowPlaying.starts, 0, "connecting starts nothing")
        try await host.send(AudioCaptureCommand(enabled: true))
        await expect { self.harness.levels.isRunning }
        await settle()
        XCTAssertEqual(harness.nowPlaying.starts, 0, "levels alone never start the adapter")

        try await host.send(NowPlayingSubscription(enabled: true))
        await expect { self.harness.nowPlaying.isRunning }
        host.drop()
        await expect { !self.harness.nowPlaying.isRunning }
        XCTAssertEqual(harness.nowPlaying.starts, 1)
    }

    // MARK: A refused start

    func testAFailedSignatureCheckIsAnErrorUntilNowPlayingIsAskedForAgain() async throws {
        harness = try Harness()
        let host = try await harness.connect()
        try await host.send(NowPlayingSubscription(enabled: true))
        await expect { self.harness.nowPlaying.isRunning }

        harness.nowPlaying.fail(.untrustedApp(-67054))
        await expect { self.harness.service.status.state == .error }
        XCTAssertEqual(harness.service.nowPlayingProblem, .untrustedApp(-67054))
        XCTAssertEqual(harness.service.status.detail, "nowPlayingUntrusted")
        await expect { host.statuses.last?.detail == "nowPlayingUntrusted" }

        try await host.send(NowPlayingSubscription(enabled: false))
        await expect { self.harness.service.status.state == .ready }
        XCTAssertNil(harness.service.nowPlayingProblem)
        await expect { host.statuses.last?.state == .ready }
    }

    func testAHelperThatDidNotStartIsReported() async throws {
        harness = try Harness()
        let host = try await harness.connect()
        try await host.send(NowPlayingSubscription(enabled: true))
        await expect { self.harness.nowPlaying.isRunning }
        harness.nowPlaying.fail(.helperDidNotStart)
        await expect { self.harness.service.status.detail == "nowPlayingFailed" }
        XCTAssertEqual(harness.service.status.state, .error)
    }
}
