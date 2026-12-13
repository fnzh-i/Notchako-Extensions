import BrowserLiveAudioContract
import BrowserLiveAudioEngine
@testable import BrowserLiveAudioService
import NotchakoExtensionKit
import NotchakoExtensionRuntime
import XCTest

/// Consent, the audio tap, levels, the activity and power limits.
@MainActor
final class CaptureTests: XCTestCase {
    private var harness: Harness!

    override func tearDown() async throws {
        await harness?.finish()
        harness = nil
    }

    private func start(consent: Bool = true) async throws -> RawHost {
        harness = try Harness(consent: consent)
        return try await harness.connect()
    }

    private func capture(_ host: RawHost, enabled: Bool = true, bands: Int = 4, rate: Int = 60) async throws {
        try await host.send(AudioCaptureCommand(enabled: enabled, bandCount: bands, maximumRate: rate))
    }

    // MARK: Status on connect

    func testWelcomeCarriesTheManifestAndAReadyStatus() async throws {
        let host = try await start(consent: false)
        XCTAssertEqual(host.welcome.manifest.id, BrowserLiveAudioExtension.identifier)
        XCTAssertEqual(host.welcome.status.state, .ready)
        XCTAssertEqual(host.welcome.status.status(of: .systemAudioCapture), .notDetermined)
        XCTAssertTrue(harness.levels.starts.isEmpty, "connecting never starts capture")
        XCTAssertFalse(harness.nowPlaying.isRunning, "connecting never starts the adapter")
    }

    func testWelcomeReportsWhatMacOSLastSaid() async throws {
        harness = try Harness(consent: true, storedPermission: true)
        let host = try await harness.connect()
        XCTAssertEqual(host.welcome.status.state, .ready)
        XCTAssertEqual(host.welcome.status.status(of: .systemAudioCapture), .granted)
    }

    // MARK: Consent

    func testWithoutConsentNothingStartsAndPermissionIsRequired() async throws {
        let host = try await start(consent: false)
        try await capture(host)
        await expect { host.statuses.last?.state == .permissionRequired }
        XCTAssertEqual(host.statuses.last?.detail, "consentRequired")
        XCTAssertEqual(host.statuses.last?.status(of: .systemAudioCapture), .notDetermined)
        XCTAssertTrue(harness.levels.starts.isEmpty, "the tap is never created without consent")
        XCTAssertTrue(host.decoded(ExtensionActivityRequest.self).isEmpty)
    }

    func testConsentInTheWindowStartsWhatNotchakoAskedFor() async throws {
        let host = try await start(consent: false)
        try await capture(host, bands: 6, rate: 30)
        await expect { host.statuses.last?.state == .permissionRequired }

        harness.service.grantCaptureConsent()
        XCTAssertEqual(harness.levels.starts.count, 1)
        XCTAssertEqual(harness.levels.lastStart?.bandCount, 6)
        XCTAssertEqual(harness.levels.lastStart?.rate, 30)
        await expect { host.statuses.last?.state == .active }
        XCTAssertTrue(harness.preferences.bool(forKey: CompanionSettings.Key.captureConsent) == true)
    }

    func testWithdrawingConsentStopsCaptureAtOnce() async throws {
        let host = try await start()
        try await capture(host)
        await expect { self.harness.levels.isRunning }

        harness.service.withdrawCaptureConsent()
        XCTAssertFalse(harness.levels.isRunning)
        XCTAssertEqual(harness.levels.stops, 1)
        await expect { host.statuses.last?.detail == "consentRequired" }
        XCTAssertEqual(harness.preferences.bool(forKey: CompanionSettings.Key.captureConsent), nil)
    }

    func testRequestPermissionOnlyShowsTheWindowAtTheAllowButton() async throws {
        let host = try await start(consent: false)
        try await host.send(ExtensionLifecycleCommand(action: .requestPermission, permission: .systemAudioCapture))
        try await host.send(ExtensionLifecycleCommand(action: .requestPermission, permission: .camera))
        await expect { self.harness.delegate.windows == [.consent] }
        await settle()
        XCTAssertEqual(harness.delegate.windows, [.consent], "another extension's permission is ignored")
        XCTAssertTrue(harness.levels.starts.isEmpty)
    }

    // MARK: Capture and the activity

    func testCaptureStartsBeginsTheActivityRenewsItAndEndsIt() async throws {
        let host = try await start()
        try await capture(host)
        await expect { host.decoded(ExtensionActivityRequest.self).count == 1 }
        let request = try XCTUnwrap(host.decoded(ExtensionActivityRequest.self).first)
        XCTAssertEqual(request.kind, .visualization)
        XCTAssertEqual(request.priority, .ambient)
        XCTAssertEqual(request.timeToLive, 30)
        XCTAssertEqual(host.statuses.last?.state, .active)
        XCTAssertEqual(harness.levels.lastStart?.bandCount, 4)
        XCTAssertEqual(harness.levels.lastStart?.rate, 60)

        // Renewed before it expires, with the same identifier.
        harness.clock.advance(by: 20)
        await expect { host.decoded(ExtensionActivityRequest.self).count == 2 }
        harness.clock.advance(by: 20)
        await expect { host.decoded(ExtensionActivityRequest.self).count == 3 }
        XCTAssertEqual(Set(host.decoded(ExtensionActivityRequest.self).map(\.id)), [request.id])

        try await capture(host, enabled: false)
        await expect { host.decoded(ExtensionActivityEnd.self).map(\.id) == [request.id] }
        XCTAssertEqual(harness.levels.stops, 1)
        await expect { host.statuses.last?.state == .ready }
        harness.clock.advance(by: 60)
        await settle()
        XCTAssertEqual(host.decoded(ExtensionActivityRequest.self).count, 3, "no renewal after the end")
    }

    func testBandCountAndRateChangesRestartTheMonitor() async throws {
        let host = try await start()
        try await capture(host, bands: 4, rate: 60)
        try await capture(host, bands: 8, rate: 30)
        await expect { self.harness.levels.starts.count == 2 }
        XCTAssertEqual(harness.levels.lastStart?.bandCount, 8)
        XCTAssertEqual(harness.levels.lastStart?.rate, 30)

        // A reading from before the change is dropped; the new shape goes through.
        harness.levels.emit([0.5, 0.5, 0.5, 0.5])
        harness.levels.emit([Float](repeating: 0.25, count: 8))
        await expect { host.levels.count == 1 }
        XCTAssertEqual(host.levels.first?.bands.count, 8)

        try await capture(host, enabled: false)
        await expect { self.harness.levels.stops == 1 }
        harness.levels.emit([Float](repeating: 0.75, count: 8))
        await settle()
        XCTAssertEqual(host.levels.count, 1, "nothing is sent after capture stopped")
    }

    func testSameRequestTwiceDoesNotRestart() async throws {
        let host = try await start()
        try await capture(host)
        try await capture(host)
        try await host.send(ExtensionLifecycleCommand(action: .reportStatus))
        await expect { host.statuses.count >= 2 }
        XCTAssertEqual(harness.levels.starts.count, 1)
    }

    // MARK: Levels

    func testLevelsAreRateLimited() async throws {
        let host = try await start()
        try await capture(host, rate: 10)
        await expect { self.harness.levels.isRunning }

        // Fifty readings at one instant: the first goes out, the newest waits.
        for step in 0..<50 { harness.levels.emit([Float](repeating: Float(step) / 100, count: 4)) }
        await expect { host.levels.count == 1 }
        await settle()
        XCTAssertEqual(host.levels.count, 1)

        harness.clock.advance(by: 0.1)
        await expect { host.levels.count == 2 }
        XCTAssertEqual(host.levels.last, AudioLevelsEvent(levels: [Float](repeating: 0.49, count: 4), signal: true))
        harness.clock.advance(by: 1)
        await settle()
        XCTAssertEqual(host.levels.count, 2, "nothing more was waiting")
    }

    func testLevelsAreReplaceableSoASlowHostGetsTheNewest() async throws {
        harness = try Harness()
        // A tiny pipe that is not read: the companion's writer stalls after a frame or two.
        let host = try await harness.connect(capacity: 160, reading: false)
        try await capture(host)
        await expect { self.harness.levels.isRunning }

        for step in 1...40 {
            harness.clock.advance(by: 0.05)
            harness.levels.emit([Float](repeating: Float(step) / 40, count: 4))
        }
        host.startReading()
        let newest = AudioLevelsEvent(levels: [Float](repeating: 1, count: 4), signal: true)
        await expect { host.levels.last == newest }
        XCTAssertLessThan(host.levels.count, 10, "older unsent levels were replaced, not queued")
        XCTAssertFalse(host.isClosed, "replaceable levels never overload the queue")
    }

    func testSilenceIsSaidOnceThenNothingUntilSoundReturns() async throws {
        let host = try await start()
        try await capture(host)
        await expect { self.harness.levels.isRunning }

        for _ in 0..<5 {
            harness.clock.advance(by: 0.1)
            harness.levels.emit([0.01, 0.02, 0.01, 0], signal: false)
        }
        await expect { host.levels.count == 1 }
        await settle()
        XCTAssertEqual(host.levels, [AudioLevelsEvent(bands: [0, 0, 0, 0], signal: false)])

        harness.clock.advance(by: 0.1)
        harness.levels.emit([0.6, 0.4, 0.2, 0.1])
        // Wait for it, or the next reading replaces it while it is still queued.
        await expect { host.levels.count == 2 }
        harness.clock.advance(by: 0.1)
        harness.levels.emit([0, 0, 0, 0], signal: false)
        harness.clock.advance(by: 0.1)
        harness.levels.emit([0, 0, 0, 0], signal: false)
        await expect { host.levels.count == 3 }
        await settle()
        XCTAssertEqual(host.levels.map(\.signal), [false, true, false])
    }

    func testSoundArrivingTellsThatMacOSAllowedCapture() async throws {
        let host = try await start()
        try await capture(host)
        await expect { host.statuses.last?.state == .active }
        XCTAssertEqual(host.statuses.last?.status(of: .systemAudioCapture), .unknown)
        harness.levels.emit([0.5, 0.5, 0.5, 0.5])
        await expect { host.statuses.last?.status(of: .systemAudioCapture) == .granted }
        XCTAssertEqual(harness.service.systemPermission, .granted)
        XCTAssertEqual(harness.preferences.bool(forKey: CompanionSettings.Key.systemPermission), true)
    }

    func testMacOSRefusingTheTapReportsDeniedAndStops() async throws {
        let host = try await start()
        harness.levels.startOutcome = .permissionDenied
        try await capture(host)
        await expect { host.statuses.last?.detail == "systemAudioDenied" }
        XCTAssertEqual(host.statuses.last?.state, .permissionRequired)
        XCTAssertEqual(host.statuses.last?.status(of: .systemAudioCapture), .denied)
        XCTAssertFalse(harness.levels.isRunning)
        XCTAssertTrue(host.decoded(ExtensionActivityRequest.self).isEmpty)
        XCTAssertTrue(harness.delegate.indicator.isEmpty)

        // A new request tries again; this time macOS allows it.
        harness.levels.startOutcome = .running
        try await capture(host)
        await expect { host.statuses.last?.state == .active }
        XCTAssertEqual(harness.levels.starts.count, 2)
    }

    func testAFailedTapIsReportedAsAnError() async throws {
        let host = try await start()
        harness.levels.startOutcome = .failed(reason: "createTap failed (-1)")
        try await capture(host)
        await expect { host.statuses.last?.state == .error }
        XCTAssertEqual(host.statuses.last?.detail, "captureFailed")
        XCTAssertFalse(harness.levels.isRunning)
    }

    // MARK: Indicator

    func testCaptureIndicatorFollowsRealCaptureAndThePreference() async throws {
        let host = try await start()
        XCTAssertTrue(harness.service.showsCaptureIndicator, "on by default")
        try await capture(host)
        await expect { self.harness.delegate.indicator == [true] }

        harness.service.setShowsCaptureIndicator(false)
        XCTAssertEqual(harness.delegate.indicator, [true, false])
        XCTAssertEqual(harness.preferences.bool(forKey: CompanionSettings.Key.showsCaptureIndicator), false)
        harness.service.setShowsCaptureIndicator(true)
        XCTAssertEqual(harness.delegate.indicator, [true, false, true])

        try await capture(host, enabled: false)
        await expect { self.harness.delegate.indicator == [true, false, true, false] }
    }

    // MARK: Power

    func testLowPowerAndHeatCapTheRateAndCriticalHeatSuspends() async throws {
        let host = try await start()
        try await capture(host, rate: 60)
        await expect { self.harness.levels.lastStart?.rate == 60 }

        harness.power.set(lowPower: true)
        XCTAssertEqual(harness.levels.lastStart?.rate, 15)
        await expect { host.statuses.last?.detail == "reducedRate" }
        harness.power.set(thermal: .serious)
        XCTAssertEqual(harness.levels.lastStart?.rate, 10)

        harness.power.set(thermal: .critical)
        XCTAssertFalse(harness.levels.isRunning)
        await expect { host.statuses.last?.detail == "thermalCritical" }
        XCTAssertEqual(host.statuses.last?.state, .suspended)
        await expect { host.decoded(ExtensionActivityEnd.self).count == 1 }

        harness.power.set(lowPower: false, thermal: .nominal)
        XCTAssertTrue(harness.levels.isRunning)
        XCTAssertEqual(harness.levels.lastStart?.rate, 60)
        await expect { host.statuses.last?.state == .active && host.statuses.last?.detail == nil }
    }

    func testARequestBelowTheCapIsKept() async throws {
        let host = try await start()
        harness.power.set(lowPower: true)
        try await capture(host, rate: 12)
        await expect { self.harness.levels.isRunning }
        XCTAssertEqual(harness.levels.lastStart?.rate, 12)
    }

    func testSleepStopsCaptureUntilNotchakoAsksAgain() async throws {
        let host = try await start()
        try await capture(host)
        await expect { self.harness.levels.isRunning }

        harness.service.systemWillSleep()
        XCTAssertFalse(harness.levels.isRunning)
        await expect { host.statuses.last?.state == .ready }
        harness.power.set(lowPower: false)
        XCTAssertFalse(harness.levels.isRunning, "nothing restarts by itself after wake")

        try await capture(host)
        await expect { self.harness.levels.isRunning }
    }

    #if DEBUG
    func testSyntheticModeSkipsConsentAndNeverShowsTheIndicator() async throws {
        harness = try Harness(consent: false, synthetic: true)
        let host = try await harness.connect()
        XCTAssertEqual(host.welcome.status.status(of: .systemAudioCapture), .unknown)
        try await capture(host)
        await expect { host.statuses.last?.state == .active }
        harness.levels.emit([0.5, 0.5, 0.5, 0.5])
        await expect { host.levels.count == 1 }
        XCTAssertTrue(harness.delegate.indicator.isEmpty)
        XCTAssertEqual(harness.service.systemPermission, .unknown, "made-up sound says nothing about macOS")
    }
    #endif
}
