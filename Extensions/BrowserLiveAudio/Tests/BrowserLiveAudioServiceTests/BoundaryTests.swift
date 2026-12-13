import BrowserLiveAudioContract
import BrowserLiveAudioEngine
@testable import BrowserLiveAudioService
import Foundation
import NotchakoExtensionKit
import NotchakoExtensionRuntime
import XCTest

/// What leaves the process (architecture section 8): band levels, the signal
/// flag, track text and small artwork. Never samples.
@MainActor
final class BoundaryTests: XCTestCase {
    private var harness: Harness!

    override func tearDown() async throws {
        await harness?.finish()
        harness = nil
    }

    static let allowedTopics: Set<String> = [
        ExtensionStatusReport.topic, ExtensionActivityRequest.topic, ExtensionActivityEnd.topic,
        AudioLevelsEvent.topic, NowPlayingEvent.topic, NowPlayingArtworkEvent.topic,
    ]

    func testAFullRunSendsOnlyTheAllowedMessages() async throws {
        harness = try Harness()
        let host = try await harness.connect()

        // Everything Notchako can ask for, and everything the engine can report.
        try await host.send(NowPlayingSubscription(enabled: true))
        try await host.send(AudioCaptureCommand(enabled: true, bandCount: 16, maximumRate: 60))
        await expect { self.harness.levels.isRunning && self.harness.nowPlaying.isRunning }
        for step in 0..<200 {
            harness.clock.advance(by: 0.02)
            let level = Float(step % 17) / 16
            harness.levels.emit([Float](repeating: level, count: 16), signal: step % 50 < 40)
        }
        let info = NowPlayingInfo(title: String(repeating: "T", count: 600), artist: "Artist", album: "Album",
                                  bundleID: "com.apple.WebKit.GPU", appBundleID: "com.apple.Safari", playing: true,
                                  rate: 1, duration: 200, elapsed: 3, timestamp: Date(), shuffleMode: 1, repeatMode: 1,
                                  supportedCommands: [0, 1, 2, 4, 5])
        let artwork = NowPlayingArtwork(id: "art-1", data: Data(repeating: 0xFF, count: 2_000))
        harness.nowPlaying.deliver(NowPlayingUpdate(info: info, artworkID: "art-1", artwork: artwork))
        try await host.send(PlaybackCommand(action: .next))
        harness.power.set(lowPower: true)
        harness.power.set(thermal: .critical)
        harness.power.set(lowPower: false, thermal: .nominal)
        harness.clock.advance(by: 25)
        try await host.send(ExtensionLifecycleCommand(action: .suspend))
        try await host.send(ExtensionLifecycleCommand(action: .resume))
        try await host.send(AudioCaptureCommand(enabled: true, bandCount: 4, maximumRate: 30))
        await expect { self.harness.levels.lastStart?.bandCount == 4 }
        harness.clock.advance(by: 0.1)
        harness.levels.emit([0.9, 0.5, 0.3, 0.1])
        try await host.send(ExtensionLifecycleCommand(action: .reportStatus))
        await settle()
        await harness.service.prepareToQuit()
        await expect { host.goodbye == .shutdown }

        let frames = host.frames
        XCTAssertFalse(frames.isEmpty)
        for frame in frames {
            XCTAssertTrue([.event, .goodbye, .ping, .pong].contains(frame.kind), "unexpected \(frame.kind) frame")
            if frame.kind == .event {
                XCTAssertTrue(Self.allowedTopics.contains(frame.topic), "unexpected topic \(frame.topic)")
            }
        }

        // Levels: one byte per band and a flag, nothing else.
        let levelFrames = frames.filter { $0.topic == AudioLevelsEvent.topic }
        XCTAssertFalse(levelFrames.isEmpty, "levels were sent (most were replaced by newer ones before writing)")
        for frame in levelFrames {
            // Sixteen bands of up to three digits, the flag and the JSON keys: at most 91 bytes.
            XCTAssertLessThanOrEqual(frame.payload.count, 100, "a level message stays within a few bytes")
            let object = try XCTUnwrap(JSONSerialization.jsonObject(with: frame.payload) as? [String: Any])
            XCTAssertEqual(Set(object.keys), ["bands", "signal"])
            let bands = try XCTUnwrap(object["bands"] as? [Int])
            XCTAssertTrue((1...16).contains(bands.count))
            XCTAssertTrue(bands.allSatisfy { (0...255).contains($0) })
            XCTAssertNotNil(try? AudioLevelsEvent.decodeChecked(frame.payload))
        }

        // Track text is clipped; artwork is the small encoded image only.
        for event in host.decoded(NowPlayingEvent.self) {
            XCTAssertLessThanOrEqual(event.info?.title.count ?? 0, NowPlayingSnapshot.maximumTextCharacters)
        }
        for frame in frames where frame.topic == NowPlayingEvent.topic {
            let object = try XCTUnwrap(JSONSerialization.jsonObject(with: frame.payload) as? [String: Any])
            XCTAssertTrue(Set(object.keys).isSubset(of: ["info", "artworkID"]))
        }
        for frame in frames where frame.topic == NowPlayingArtworkEvent.topic {
            let event = try ExtensionJSON.decode(NowPlayingArtworkEvent.self, from: frame.payload)
            XCTAssertLessThanOrEqual(event.data.count, NowPlayingArtworkEvent.maximumBytes)
        }
        // Every message that is sent validates against the contract.
        for frame in frames where frame.kind == .event {
            XCTAssertNoThrow(try ExtensionEvent(topic: frame.topic, payload: frame.payload).validated())
        }
    }
}

private extension AudioLevelsEvent {
    static func decodeChecked(_ payload: Data) throws -> AudioLevelsEvent {
        try ExtensionEvent(topic: topic, payload: payload).decode(AudioLevelsEvent.self)
    }
}

private extension ExtensionEvent {
    /// Decodes the body with the type its topic names, which also validates it.
    func validated() throws {
        switch topic {
        case ExtensionStatusReport.topic: _ = try decode(ExtensionStatusReport.self)
        case ExtensionActivityRequest.topic: _ = try decode(ExtensionActivityRequest.self)
        case ExtensionActivityEnd.topic: _ = try decode(ExtensionActivityEnd.self)
        case AudioLevelsEvent.topic: _ = try decode(AudioLevelsEvent.self)
        case NowPlayingEvent.topic: _ = try decode(NowPlayingEvent.self)
        case NowPlayingArtworkEvent.topic: _ = try decode(NowPlayingArtworkEvent.self)
        default: throw ExtensionError.schema(topic: topic, reason: "Not an allowed topic.")
        }
    }
}
