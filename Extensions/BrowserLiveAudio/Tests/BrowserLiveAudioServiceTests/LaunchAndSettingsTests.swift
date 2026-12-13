@testable import BrowserLiveAudioService
import Foundation
import XCTest

final class LaunchAndSettingsTests: XCTestCase {
    func testURLsSelectTheLaunchMode() throws {
        XCTAssertEqual(LaunchRequest(url: try XCTUnwrap(URL(string: "notchako-liveaudio://background"))), .background)
        XCTAssertEqual(LaunchRequest(url: try XCTUnwrap(URL(string: "notchako-liveaudio://settings"))), .settings)
        XCTAssertEqual(LaunchRequest(url: try XCTUnwrap(URL(string: "NOTCHAKO-LIVEAUDIO://Settings"))), .settings)
        XCTAssertNil(LaunchRequest(url: try XCTUnwrap(URL(string: "notchako-liveaudio://record"))))
        XCTAssertNil(LaunchRequest(url: try XCTUnwrap(URL(string: "notchako-notchwho://settings"))))
        XCTAssertNil(LaunchRequest(url: try XCTUnwrap(URL(string: "https://background"))))
    }

    func testArgumentsSelectTheLaunchMode() {
        XCTAssertEqual(LaunchRequest(arguments: ["BrowserLiveAudio", "--background"]), .background)
        XCTAssertEqual(LaunchRequest(arguments: ["BrowserLiveAudio", "--settings"]), .settings)
        XCTAssertEqual(LaunchRequest(arguments: ["BrowserLiveAudio", "--background", "--settings"]), .settings)
        XCTAssertNil(LaunchRequest(arguments: ["BrowserLiveAudio"]))
        XCTAssertNil(LaunchRequest(arguments: ["--background"]), "the first argument is the program")
        XCTAssertNil(LaunchRequest(arguments: ["BrowserLiveAudio", "-psn_0_12345"]))
    }

    func testSchemeMatchesTheDescriptor() {
        XCTAssertEqual(LaunchRequest.scheme, "notchako-liveaudio")
    }

    func testSettingsDefaults() {
        let store = InMemoryPreferenceStore()
        let settings = CompanionSettings(store: store)
        XCTAssertFalse(settings.hasCaptureConsent, "no consent until the user gives it")
        XCTAssertTrue(settings.showsCaptureIndicator, "the indicator is on by default")
        XCTAssertEqual(settings.systemPermission, .unknown)

        settings.hasCaptureConsent = true
        settings.showsCaptureIndicator = false
        settings.systemPermission = .denied
        XCTAssertEqual(store.bool(forKey: CompanionSettings.Key.captureConsent), true)
        XCTAssertEqual(store.bool(forKey: CompanionSettings.Key.showsCaptureIndicator), false)
        XCTAssertEqual(store.bool(forKey: CompanionSettings.Key.systemPermission), false)

        settings.hasCaptureConsent = false
        settings.showsCaptureIndicator = true
        settings.systemPermission = .unknown
        XCTAssertNil(store.bool(forKey: CompanionSettings.Key.captureConsent))
        XCTAssertNil(store.bool(forKey: CompanionSettings.Key.showsCaptureIndicator))
        XCTAssertNil(store.bool(forKey: CompanionSettings.Key.systemPermission))
    }

    func testThePackagedManifestDescribesThisCompanion() throws {
        let manifest = try packageManifest()
        XCTAssertEqual(manifest.id, "dev.fnsh.notchako.audio")
        XCTAssertEqual(manifest.permissions, [.systemAudioCapture])
    }

    #if DEBUG
    func testADebugBuildCanReadTheManifestFromAFile() throws {
        let path = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("manifest.json").path
        let manifest = try LiveAudioService.bundledManifest(environment: ["BROWSERLIVEAUDIO_MANIFEST": path])
        XCTAssertEqual(manifest, try packageManifest())
    }
    #endif

    func testAppWithoutAManifestFailsToRead() {
        // The test runner is not the app bundle, so there is no manifest to read.
        XCTAssertThrowsError(try LiveAudioService.bundledManifest(environment: [:], bundle: Bundle(for: Self.self)))
    }
}
