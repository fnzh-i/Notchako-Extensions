import Foundation
import NotchakoExtensionKit
import NotchakoExtensionRuntime
import NotchWhoContract
import Testing
@testable import NotchWhoService

@MainActor
struct LifecycleCommandTests {
    @Test func suspendCancelsAndResumeOnlyClearsTheState() async throws {
        let harness = Harness()
        try await harness.connect()
        try harness.send(.startTest)
        #expect(await eventually { harness.engine.isSessionRunning })

        try harness.send(.suspend)
        #expect(await eventually { harness.reports().last?.state == .suspended })
        #expect(harness.engine.cancelCalls == 1)
        #expect(harness.service.isSuspended)

        // Suspended: a test does not start.
        try harness.send(.startTest)
        try harness.send(.resume)
        #expect(await eventually { harness.reports().last?.state == .ready })
        #expect(harness.engine.testCalls == 1)
        // Resume starts nothing by itself.
        await settle()
        #expect(harness.engine.testCalls == 1)
        #expect(!harness.engine.isSessionRunning)
        await harness.tearDown()
    }

    @Test func openSettingsAndEnrollmentOnlyShowTheWindow() async throws {
        let harness = Harness()
        try await harness.connect()
        try harness.send(.openSettings)
        try harness.send(.openEnrollment)
        #expect(await eventually { harness.delegate.screens == [.settings, .enrollment] })
        // Enrollment is started by the user in the window, never remotely.
        #expect(harness.engine.testCalls == 0)
        #expect(harness.engine.cameraStarts == 0)
        await harness.tearDown()
    }

    @Test func reportStatusSendsItAgain() async throws {
        let harness = Harness()
        try await harness.connect()
        #expect(await eventually { harness.reports().count == 1 && harness.statuses().count == 1 })
        try harness.send(.reportStatus)
        #expect(await eventually { harness.reports().count == 2 && harness.statuses().count == 2 })
        await harness.tearDown()
    }

    @Test func shutdownSaysGoodbyeAndQuitsWithoutAWindow() async throws {
        let harness = Harness()
        let host = try await harness.connect()
        try harness.send(.startTest)
        #expect(await eventually { harness.engine.isSessionRunning })
        try harness.send(.shutdown)
        #expect(await host.end == .goodbye(.shutdown, fromPeer: true))
        #expect(await eventually { harness.delegate.quitRequests == 1 })
        #expect(harness.engine.stopCalls >= 1)
        #expect(!harness.engine.isSessionRunning)
        await harness.tearDown()
    }

    @Test func shutdownKeepsTheAppWhileItsWindowIsOpen() async throws {
        let harness = Harness()
        let host = try await harness.connect()
        harness.service.setWindowOpen(true)
        try harness.send(.shutdown)
        #expect(await host.end == .goodbye(.shutdown, fromPeer: true))
        await settle()
        #expect(harness.delegate.quitRequests == 0)
        #expect(!harness.service.isWaitingToQuit)

        // Closing the window starts the usual wait.
        harness.service.setWindowOpen(false)
        #expect(harness.service.isWaitingToQuit)
        await harness.tearDown()
    }

    @Test func requestPermissionAsksOnlyWhenNeverAsked() async throws {
        let harness = Harness(camera: .notDetermined)
        try await harness.connect()
        try harness.send(.requestPermission, permission: .camera)
        #expect(await eventually { harness.camera.requestCount == 1 })
        #expect(await eventually { harness.reports().last?.status(of: .camera) == .granted })
        #expect(harness.delegate.screens.isEmpty)

        // Already answered: the window explains instead of asking again.
        try harness.send(.requestPermission, permission: .camera)
        #expect(await eventually { harness.delegate.screens == [.cameraPermission] })
        #expect(harness.camera.requestCount == 1)

        // Another permission is not NotchWho's to ask for.
        try harness.send(.requestPermission, permission: .systemAudioCapture)
        try harness.send(.reportStatus)
        #expect(await eventually { harness.reports().count >= 3 })
        #expect(harness.camera.requestCount == 1)
        await harness.tearDown()
    }

    @Test func deniedCameraIsExplainedNotAskedFor() async throws {
        let harness = Harness(camera: .denied)
        let host = try await harness.connect()
        #expect(host.initialStatus.state == .permissionRequired)
        try harness.send(.requestPermission, permission: .camera)
        #expect(await eventually { harness.delegate.screens == [.cameraPermission] })
        #expect(harness.camera.requestCount == 0)
        await harness.tearDown()
    }

    @Test func nothingButRequestPermissionAsksForAPermission() async throws {
        let harness = Harness(camera: .notDetermined)
        try await harness.connect()
        for action in NotchWhoCommand.Action.allCases { try harness.send(action) }
        for action in ExtensionLifecycleCommand.Action.allCases where action != .requestPermission && action != .shutdown {
            try harness.send(action)
        }
        try harness.send(.reportStatus)
        #expect(await eventually { harness.reports().count >= 3 })
        await settle()
        #expect(harness.camera.requestCount == 0)
        await harness.tearDown()
    }

    @Test func malformedCommandIsASchemaFailure() async throws {
        let harness = Harness()
        let host = try await harness.connect()
        try host.send(ExtensionCommand(topic: NotchWhoCommand.topic, payload: Data(#"{"action":"selfDestruct"}"#.utf8)))
        #expect(await eventually { harness.service.rejectedCommands == 1 })
        #expect(host.currentEnd == nil)
        #expect(harness.engine.testCalls == 0)

        // Three on one connection end it, as the kit's rules say.
        try host.send(ExtensionCommand(topic: ExtensionLifecycleCommand.topic, payload: Data(#"{"action":"requestPermission"}"#.utf8)))
        try host.send(ExtensionCommand(topic: NotchWhoCommand.topic, payload: Data("[]".utf8)))
        #expect(await eventually { harness.service.rejectedCommands == 3 })
        if case .lost = await host.end {} else { Issue.record("the connection should be lost") }
        await harness.tearDown()
    }
}

@MainActor
struct HostGoneTests {
    @Test func hostGoneCancelsATestItStarted() async throws {
        let harness = Harness()
        let host = try await harness.connect()
        harness.service.setWindowOpen(true)
        try harness.send(.startTest)
        #expect(await eventually { harness.engine.isSessionRunning })
        await host.close(.hostQuit)
        #expect(await eventually { !harness.service.isHostConnected })
        #expect(harness.engine.cancelCalls == 1)
        #expect(harness.delegate.quitRequests == 0)   // the window is open
        await harness.tearDown()
    }

    @Test func hostGoneLeavesTheWindowsOwnSession() async throws {
        let harness = Harness()
        let host = try await harness.connect()
        harness.service.setWindowOpen(true)
        harness.engine.startWindowSession()
        await host.close(.idle)
        #expect(await eventually { !harness.service.isHostConnected })
        await settle()
        #expect(harness.engine.cancelCalls == 0)
        #expect(harness.engine.isSessionRunning)
        await harness.tearDown()
    }

    @Test func goodbyeForQuittingOrTurningOffQuitsAtOnce() async throws {
        for reason in [ExtensionGoodbye.Reason.hostQuit, .disabled] {
            let harness = Harness()
            let host = try await harness.connect()
            await host.close(reason)
            #expect(await eventually { harness.delegate.quitRequests == 1 })
            #expect(!harness.service.isWaitingToQuit)
            await harness.tearDown()
        }
    }

    @Test func goodbyeWhileTheWindowIsOpenKeepsTheApp() async throws {
        let harness = Harness()
        let host = try await harness.connect()
        harness.service.setWindowOpen(true)
        await host.close(.hostQuit)
        #expect(await eventually { !harness.service.isHostConnected })
        await settle()
        #expect(harness.delegate.quitRequests == 0)
        #expect(!harness.service.isWaitingToQuit)
        await harness.tearDown()
    }

    @Test func otherGoodbyesWaitBeforeQuitting() async throws {
        let harness = Harness()
        let host = try await harness.connect()
        await host.close(.idle)
        #expect(await eventually { harness.service.isWaitingToQuit })
        #expect(harness.delegate.quitRequests == 0)
        await harness.tearDown()
    }
}

@MainActor
struct QuitRuleTests {
    @Test func quitsTwentySecondsAfterTheLastReason() async throws {
        let harness = Harness()
        harness.start()
        // Started with no host and no window: the wait starts at once.
        #expect(harness.service.isWaitingToQuit)
        await settle()
        harness.clock.advance(by: NotchWhoService.idleQuitDelay - 1)
        await settle()
        #expect(harness.delegate.quitRequests == 0)
        harness.clock.advance(by: 1)
        #expect(await eventually { harness.delegate.quitRequests == 1 })
        #expect(!harness.service.isWaitingToQuit)
        await harness.tearDown()
    }

    @Test func theDelayDefaultsToTwentySeconds() {
        #expect(NotchWhoService.idleQuitDelay == 20)
        #expect(Harness().service.idleQuitDelay == 20)
    }

    @Test func aShorterDelayCanBeGiven() async throws {
        let harness = Harness(idleQuitDelay: 1.5)
        #expect(harness.service.idleQuitDelay == 1.5)
        harness.start()
        #expect(harness.service.isWaitingToQuit)
        await settle()
        harness.clock.advance(by: 1.4)
        await settle()
        #expect(harness.delegate.quitRequests == 0)
        harness.clock.advance(by: 0.1)
        #expect(await eventually { harness.delegate.quitRequests == 1 })
        await harness.tearDown()
    }

    @Test func eachReasonStopsTheTimer() async throws {
        let harness = Harness()
        harness.start()
        #expect(harness.service.isWaitingToQuit)

        // A window.
        harness.service.setWindowOpen(true)
        #expect(!harness.service.isWaitingToQuit)
        harness.service.setWindowOpen(false)
        #expect(harness.service.isWaitingToQuit)

        // A running session.
        harness.engine.startWindowSession()
        #expect(await eventually { !harness.service.isWaitingToQuit })
        harness.engine.finish(.idle)
        #expect(await eventually { harness.service.isWaitingToQuit })

        // A host, until it is lost.
        try await harness.connect()
        #expect(!harness.service.isWaitingToQuit)
        harness.dropHost()
        #expect(await eventually { harness.service.isWaitingToQuit })
        await settle()
        harness.clock.advance(by: NotchWhoService.idleQuitDelay)
        #expect(await eventually { harness.delegate.quitRequests == 1 })
        await harness.tearDown()
    }

    @Test func aLostConnectionWaitsTooAndCancelsItsTest() async throws {
        let harness = Harness()
        try await harness.connect()
        try harness.send(.startTest)
        #expect(await eventually { harness.engine.isSessionRunning })
        // No goodbye: the host vanished.
        harness.dropHost()
        #expect(await eventually { harness.engine.cancelCalls == 1 })
        #expect(await eventually { harness.service.isWaitingToQuit })
        await harness.tearDown()
    }
}
