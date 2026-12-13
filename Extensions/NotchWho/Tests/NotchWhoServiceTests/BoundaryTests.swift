import Foundation
import NotchakoExtensionKit
import NotchakoExtensionRuntime
import NotchWhoContract
import Testing
@testable import NotchWhoService

/// Only phases, booleans and permission states may leave NotchWho.
@MainActor
struct BoundaryTests {
    static let allowedTopics: Set<String> = [
        NotchWhoPhaseEvent.topic, NotchWhoStatusEvent.topic,
        ExtensionStatusReport.topic, ExtensionActivityRequest.topic, ExtensionActivityEnd.topic,
    ]

    @Test func aFullSessionSendsOnlyAllowedMessages() async throws {
        let harness = Harness(camera: .notDetermined)
        let host = try await harness.connect()
        try harness.send(.requestPermission, permission: .camera)
        #expect(await eventually { harness.camera.requestCount == 1 })
        try harness.send(.reportStatus)

        // A complete recognition, phase by phase.
        try harness.send(.startTest)
        #expect(await eventually { harness.engine.isSessionRunning })
        for phase: NotchWhoPhase in [.searching, .faceDetected, .verifying, .livenessChallenge(.up), .poorLighting,
                                     .retry, .verifying, .recognized, .welcome] {
            harness.engine.phase = phase
            await settle(5)
        }
        await settle()
        harness.clock.advance(by: NotchWhoService.activityRenewalInterval)
        await settle()
        harness.engine.finish(.idle)

        // A second one that ends with a held result.
        try harness.send(.startTest)
        #expect(await eventually { harness.engine.testCalls == 2 })
        harness.engine.finish(.unrecognized)
        await settle()
        harness.clock.advance(by: NotchWhoService.resultHold)

        // The camera handoff and a pause.
        try harness.send(.hostCameraBusy)
        try harness.send(.hostCameraFree)
        try harness.send(.suspend)
        try harness.send(.resume)
        harness.engine.hasProfile = false
        try harness.send(.reportStatus)
        #expect(await eventually { harness.ends().count == 2 })
        try harness.send(.shutdown)
        _ = await host.end

        #expect(!harness.sent.isEmpty)
        #expect(Set(harness.sent.map(\.topic)).isSubset(of: Self.allowedTopics))
        #expect(Set(harness.received.events.map(\.topic)).isSubset(of: Self.allowedTopics))
        for event in harness.sent + harness.received.events {
            let json = try JSONSerialization.jsonObject(with: event.payload, options: [.fragmentsAllowed])
            #expect(!Self.containsNumberArray(json), "\(event.topic) carries an array of numbers")
            #expect(!Self.containsBlob(json), "\(event.topic) carries a data blob")
            #expect(event.payload.count < 512, "\(event.topic) is larger than a status or phase needs")
        }
    }

    @Test func theScannerCatchesWhatItShould() throws {
        let embedding = try JSONSerialization.jsonObject(with: Data(#"{"phase":{"state":"idle"},"v":[0.1,0.2,0.3]}"#.utf8))
        #expect(Self.containsNumberArray(embedding))
        let blob = try JSONEncoder().encode(["frame": Data(repeating: 7, count: 64)])
        #expect(Self.containsBlob(try JSONSerialization.jsonObject(with: blob)))
        let phase = try ExtensionEvent(NotchWhoPhaseEvent(activity: UUID(), phase: .livenessChallenge(.left)))
        let parsed = try JSONSerialization.jsonObject(with: phase.payload)
        #expect(!Self.containsNumberArray(parsed))
        #expect(!Self.containsBlob(parsed))
    }

    /// Any array made only of numbers, at any depth.
    static func containsNumberArray(_ value: Any) -> Bool {
        switch value {
        case let array as [Any]:
            if !array.isEmpty, array.allSatisfy({ $0 is NSNumber }) { return true }
            return array.contains(where: containsNumberArray)
        case let object as [String: Any]:
            return object.values.contains(where: containsNumberArray)
        default:
            return false
        }
    }

    /// A long string made only of base64 characters: how JSON carries `Data`.
    static func containsBlob(_ value: Any) -> Bool {
        switch value {
        case let text as String:
            let base64 = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/=")
            return text.count >= 24 && text.unicodeScalars.allSatisfy(base64.contains)
        case let array as [Any]:
            return array.contains(where: containsBlob)
        case let object as [String: Any]:
            return object.values.contains(where: containsBlob)
        default:
            return false
        }
    }
}
