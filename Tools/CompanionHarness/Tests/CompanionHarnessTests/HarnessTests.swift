import Foundation
import HarnessSupport
import NotchakoExtensionKit
import NotchWhoContract
import NotchWhoService
import Testing
@testable import LiveAudioHarness
@testable import NotchWhoHarness

private let environment = ["NOTCHAKO_EXTENSION_IPC_DIR": "/tmp/nkh-test"]

@Suite struct ArgumentTests {
    @Test func backgroundStartWithEveryOption() throws {
        let options = try NotchWhoHarness.Options(
            arguments: ["--background", "--idle-delay", "2", "--allow-host", "com.example.runner",
                        "--script", "initializing,searching,livenessChallenge-left,recognized",
                        "--phase-interval", "0.1", "--camera", "notDetermined", "--manifest", "/tmp/m.json"],
            environment: environment)
        #expect(options.common.launchMode == .background)
        #expect(options.common.idleDelay == 2)
        #expect(options.common.allowedHosts == ["com.example.runner"])
        #expect(options.common.manifest?.path == "/tmp/m.json")
        #expect(options.common.socketDirectory.path == "/tmp/nkh-test")
        #expect(options.script == [.initializing, .searching, .livenessChallenge(.left), .recognized])
        #expect(options.interval == 0.1)
        #expect(options.camera == .notDetermined)
    }

    @Test func defaultsMatchTheApp() throws {
        let options = try NotchWhoHarness.Options(arguments: [], environment: environment)
        #expect(options.common.launchMode == .user)
        #expect(options.common.idleDelay == 20)
        #expect(options.script == ScriptedEngine.defaultScript)
        #expect(options.camera == .granted)
    }

    @Test func launchURLsSetTheMode() throws {
        let background = try LiveAudioHarness.Options(arguments: ["notchako-liveaudio://background"], environment: environment)
        #expect(background.common.launchMode == .background)
        let settings = try NotchWhoHarness.Options(arguments: ["notchako-notchwho://settings"], environment: environment)
        #expect(settings.common.launchMode == .settings)
        #expect(throws: HarnessUsageError.self) {
            try NotchWhoHarness.Options(arguments: ["notchako-liveaudio://background"], environment: environment)
        }
    }

    @Test func mistakesAreRefused() {
        let bad: [[String]] = [
            ["--idle-delay"], ["--idle-delay", "-1"], ["--idle-delay", "soon"], ["--unknown"],
            ["--script", "idle"], ["--script", "searching,nope"], ["--camera", "unknown"],
        ]
        for arguments in bad {
            #expect(throws: HarnessUsageError.self) { try NotchWhoHarness.Options(arguments: arguments, environment: environment) }
        }
        #expect(throws: HarnessUsageError.self) { try LiveAudioHarness.Options(arguments: ["--misbehave", "loud"], environment: environment) }
    }

    @Test func theSocketFolderMustBeNamed() {
        #expect(throws: HarnessUsageError.self) { try LiveAudioHarness.Options(arguments: [], environment: [:]) }
        #expect(throws: HarnessUsageError.self) {
            try LiveAudioHarness.Options(arguments: [], environment: ["NOTCHAKO_EXTENSION_IPC_DIR": ""])
        }
    }

    @Test func misbehaviourIsParsed() throws {
        let options = try LiveAudioHarness.Options(arguments: ["--misbehave", "schema"], environment: environment)
        #expect(options.fault == .schema)
    }
}

@Suite struct PhaseNameTests {
    @Test func everyPhaseHasAName() {
        let phases: [NotchWhoPhase] = [.idle, .initializing, .searching, .faceDetected, .verifying, .recognized, .welcome,
                                       .unrecognized, .retry, .poorLighting, .timeout, .cameraUnavailable,
                                       .authenticationFallback] + LookDirection.allCases.map { .livenessChallenge($0) }
        for phase in phases { #expect(NotchWhoPhase(scriptName: phase.scriptName) == phase) }
    }
}

@MainActor
@Suite struct ScriptedEngineTests {
    @Test func playsTheScriptInOrderThenGoesIdle() async {
        let engine = ScriptedEngine(script: [.initializing, .searching, .recognized], interval: 0.01, resultHold: 0.01)
        var seen: [NotchWhoPhase] = []
        engine.onPhaseChange = { seen.append($0) }
        await engine.testRecognition()
        #expect(seen == [.initializing, .searching, .recognized, .idle])
        #expect(!engine.isBusy)
        #expect(!engine.isSessionRunning)
        #expect(engine.sessionsStarted == 1)
    }

    @Test func aBusyCameraShowsCameraUnavailable() async {
        let engine = ScriptedEngine(interval: 0.01, resultHold: 0.01)
        engine.captureIsAllowed = { false }
        var seen: [NotchWhoPhase] = []
        engine.onPhaseChange = { seen.append($0) }
        await engine.testRecognition()
        #expect(seen == [.cameraUnavailable, .idle])
    }

    @Test func cancelStopsAtOnce() async {
        let engine = ScriptedEngine(script: [.initializing, .searching], interval: 5, resultHold: 5)
        var seen: [NotchWhoPhase] = []
        engine.onPhaseChange = { seen.append($0) }
        let session = Task { await engine.testRecognition() }
        while seen.isEmpty { await Task.yield() }
        engine.cancel()
        #expect(seen == [.initializing, .idle])
        #expect(!engine.isBusy)
        session.cancel()
        await session.value
        #expect(seen == [.initializing, .idle])
    }
}

@Suite struct ClockTests {
    @MainActor
    @Test func theAppDelayIsTheServicesOwn() {
        #expect(NotchWhoHarness.appIdleDelay == NotchWhoService.idleQuitDelay)
    }

    @MainActor
    @Test func theHarnessHandsItsDelayToTheService() throws {
        #if DEBUG
        let options = try NotchWhoHarness.Options(arguments: ["--idle-delay", "1.5"],
                                                  environment: ["NOTCHAKO_EXTENSION_IPC_DIR": NSTemporaryDirectory()])
        let harness = NotchWhoHarness(options: options, log: HarnessLog(tool: "test"))
        #expect(harness.serviceIdleQuitDelay == 1.5)
        #endif
    }

    @Test func cameraRequestPlaysAUserWhoAgrees() async {
        let camera = FixedCameraAuthorization(.notDetermined)
        #expect(await camera.requestAccess())
        #expect(camera.status() == .granted)
        let denied = FixedCameraAuthorization(.denied)
        #expect(await denied.requestAccess() == false)
        #expect(denied.status() == .denied)
    }
}

@Suite struct LogTests {
    @Test func everyLineEndsWithItsTime() {
        let log = HarnessLog(tool: "liveaudio-harness", clock: { Date(timeIntervalSince1970: 1_797_154_867.25) })
        #expect(log.line("host-connected", []) == "liveaudio-harness host-connected t=2026-12-13T09:41:07.250Z\n")
        #expect(log.line("capture", ["state=running"])
            == "liveaudio-harness capture state=running t=2026-12-13T09:41:07.250Z\n")
    }

    @Test func launchToHandshakeCanBeReadFromTwoLines() throws {
        let format = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
        let launched = Date(timeIntervalSince1970: 1_797_154_867.25)
        let connected = launched.addingTimeInterval(0.375)
        let first = try format.parse(HarnessLog.timestamp(launched))
        let second = try format.parse(HarnessLog.timestamp(connected))
        #expect(abs(second.timeIntervalSince(first) - 0.375) < 0.001)
    }
}
