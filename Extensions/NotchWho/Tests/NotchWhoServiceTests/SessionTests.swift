import Foundation
import NotchakoExtensionKit
import NotchakoExtensionRuntime
import NotchWhoContract
import Testing
@testable import NotchWhoService

@MainActor
struct SessionTests {
    @Test func phasesAreMirroredAsOneRenewedActivity() async throws {
        let harness = Harness()
        try await harness.connect()
        try harness.send(.startTest)
        #expect(await eventually { harness.phases().count == 1 })

        let request = try #require(harness.requests().first)
        #expect(request.kind == .recognition)
        #expect(request.priority == .urgent)
        #expect(request.timeToLive == ExtensionActivityRequest.maximumTimeToLive)
        #expect(harness.phases().first == NotchWhoPhaseEvent(activity: request.id, phase: .initializing))
        // The activity request goes out before its first phase.
        let topics = harness.received.events.map(\.topic)
        let begin = try #require(topics.firstIndex(of: ExtensionActivityRequest.topic))
        let phase = try #require(topics.firstIndex(of: NotchWhoPhaseEvent.topic))
        #expect(begin < phase)

        harness.engine.phase = .searching
        #expect(await eventually { harness.phases().last?.phase == .searching })
        harness.engine.phase = .livenessChallenge(.left)
        #expect(await eventually { harness.phases().last?.phase == .livenessChallenge(.left) })
        #expect(Set(harness.phases().map(\.activity)) == [request.id])

        // Renewed before it expires, with the same identifier, for as long as the session lasts.
        await settle()
        harness.clock.advance(by: NotchWhoService.activityRenewalInterval)
        #expect(await eventually { harness.requests().count == 2 })
        await settle()
        harness.clock.advance(by: NotchWhoService.activityRenewalInterval)
        #expect(await eventually { harness.requests().count == 3 })
        #expect(Set(harness.requests().map(\.id)) == [request.id])
        #expect(NotchWhoService.activityRenewalInterval < ExtensionActivityRequest.maximumTimeToLive)

        // Idle ends it: the idle phase, then the end.
        harness.engine.phase = .verifying
        harness.engine.finish(.idle)
        #expect(await eventually { harness.ends().count == 1 })
        #expect(harness.ends().first?.id == request.id)
        #expect(harness.phases().last == NotchWhoPhaseEvent(activity: request.id, phase: .idle))
        #expect(harness.service.activity == nil)

        // No renewals once it ended.
        await settle()
        harness.clock.advance(by: NotchWhoService.activityRenewalInterval * 3)
        await settle()
        #expect(harness.requests().count == 3)

        // The next session is a new activity.
        try harness.send(.startTest)
        #expect(await eventually { harness.requests().count == 4 })
        #expect(harness.requests().last?.id != request.id)
        await harness.tearDown()
    }

    @Test func aResultLeavesTheNotchAfterItsHold() async throws {
        let harness = Harness()
        try await harness.connect()
        try harness.send(.startTest)
        #expect(await eventually { harness.requests().count == 1 })

        // The engine still holds its welcome: the activity stays.
        harness.engine.phase = .welcome
        await settle()
        harness.clock.advance(by: NotchWhoService.resultHold)
        await settle()
        #expect(harness.ends().isEmpty)

        // The engine finished but kept a result on screen: it goes after the hold.
        harness.engine.finish(.unrecognized)
        await settle()
        harness.clock.advance(by: NotchWhoService.resultHold)
        #expect(await eventually { harness.ends().count == 1 })
        #expect(harness.phases().last?.phase == .idle)
        await harness.tearDown()
    }

    @Test func noHostMeansNothingIsSentAndSessionsStillWork() async throws {
        let harness = Harness()
        harness.start()
        harness.engine.startWindowSession()
        harness.engine.phase = .searching
        harness.engine.finish(.idle)
        await settle()
        #expect(harness.sent.isEmpty)
        #expect(harness.engine.cameraStarts == 1)
        await harness.tearDown()
    }

    @Test func aHostConnectingMidSessionSeesIt() async throws {
        let harness = Harness()
        harness.start()
        harness.engine.startWindowSession()
        harness.engine.phase = .searching
        try await harness.connect()
        #expect(await eventually { harness.phases().last?.phase == .searching })
        #expect(harness.requests().count == 1)
        await harness.tearDown()
    }

    @Test func cancelStopsTheSession() async throws {
        let harness = Harness()
        try await harness.connect()
        try harness.send(.startTest)
        #expect(await eventually { harness.engine.isSessionRunning })
        try harness.send(.cancel)
        #expect(await eventually { harness.engine.cancelCalls == 1 })
        #expect(await eventually { harness.ends().count == 1 })
        #expect(!harness.engine.isSessionRunning)
        await harness.tearDown()
    }

    @Test func refusedTestsNeverReachTheCamera() async throws {
        for setup in [{ (e: FakeEngine) in e.enabled = false },
                      { (e: FakeEngine) in e.modelsReady = false },
                      { (e: FakeEngine) in e.hasProfile = false }] {
            let harness = Harness(configure: setup)
            try await harness.connect()
            try harness.send(.startTest)
            #expect(await eventually { harness.engine.testCalls == 1 })
            await settle()
            #expect(harness.engine.cameraStarts == 0)
            await harness.tearDown()
        }
    }

    @Test func hostCameraBusyCancelsAndBlocks() async throws {
        let harness = Harness()
        try await harness.connect()
        try harness.send(.startTest)
        #expect(await eventually { harness.engine.isSessionRunning })

        try harness.send(.hostCameraBusy)
        #expect(await eventually { harness.service.hostCameraBusy })
        #expect(harness.engine.cancelCalls == 1)
        #expect(!harness.engine.captureIsAllowed())

        // While busy a test does not get the camera, and the notch says so.
        try harness.send(.startTest)
        #expect(await eventually { harness.engine.testCalls == 2 })
        #expect(await eventually { harness.phases().last?.phase == .cameraUnavailable })
        #expect(harness.engine.cameraStarts == 1)

        try harness.send(.hostCameraFree)
        #expect(await eventually { !harness.service.hostCameraBusy })
        #expect(harness.engine.captureIsAllowed())
        await harness.tearDown()
    }

    @Test func aTestNeverAsksForTheCameraItself() async throws {
        // Only requestPermission may ask macOS. A test waits until the camera was asked for.
        let harness = Harness(camera: .notDetermined)
        try await harness.connect()
        try harness.send(.startTest)
        try harness.send(.reportStatus)
        #expect(await eventually { harness.reports().count >= 2 })
        #expect(harness.engine.testCalls == 0)
        #expect(harness.camera.requestCount == 0)
        await harness.tearDown()
    }
}
