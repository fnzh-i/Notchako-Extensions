import XCTest
import BrowserLiveAudioContract
import NotchWhoContract
@testable import NotchakoExtensionKit

final class WireFormatTests: XCTestCase {
    func testFrameRoundTrip() throws {
        let frame = ExtensionFrame(kind: .event, session: UUID(), sequence: 42, topic: "audio.levels",
                                   payload: Data(#"{"bands":[1,2,3,4],"signal":true}"#.utf8))
        var buffer = try ExtensionFrameCodec.encode(frame)
        XCTAssertEqual(buffer.count, ExtensionWire.lengthPrefixBytes + ExtensionWire.headerBytes + 12 + frame.payload.count)
        XCTAssertEqual(try ExtensionFrameCodec.decode(from: &buffer), frame)
        XCTAssertTrue(buffer.isEmpty)
    }

    func testTwoFramesAndAPartialTail() throws {
        let first = ExtensionFrame(kind: .ping, session: ExtensionFrame.noSession, sequence: 1)
        let second = ExtensionFrame(kind: .pong, session: ExtensionFrame.noSession, sequence: 2)
        var buffer = try ExtensionFrameCodec.encode(first) + ExtensionFrameCodec.encode(second)
        let tail = try ExtensionFrameCodec.encode(first)
        buffer.append(tail.prefix(tail.count - 1))
        XCTAssertEqual(try ExtensionFrameCodec.decode(from: &buffer), first)
        XCTAssertEqual(try ExtensionFrameCodec.decode(from: &buffer), second)
        XCTAssertNil(try ExtensionFrameCodec.decode(from: &buffer))
        buffer.append(tail.suffix(1))
        XCTAssertEqual(try ExtensionFrameCodec.decode(from: &buffer), first)
    }

    func testDecodingWorksOnASliceWithANonZeroStartIndex() throws {
        let frame = ExtensionFrame(kind: .command, session: UUID(), sequence: 7, topic: "kit.lifecycle")
        var buffer = Data([0xFF, 0xFF, 0xFF]) + (try ExtensionFrameCodec.encode(frame))
        buffer = buffer.dropFirst(3)
        XCTAssertEqual(try ExtensionFrameCodec.decode(from: &buffer), frame)
        XCTAssertTrue(buffer.isEmpty)
    }

    func testMalformedFramesAreRejected() throws {
        let valid = try ExtensionFrameCodec.encode(ExtensionFrame(kind: .event, session: UUID(), sequence: 1, topic: "a.b"))

        var badMagic = valid
        badMagic[4] = 0
        XCTAssertThrowsError(try ExtensionFrameCodec.decode(from: &badMagic))

        var badVersion = valid
        badVersion[6] = 9
        XCTAssertThrowsError(try ExtensionFrameCodec.decode(from: &badVersion))

        var badKind = valid
        badKind[7] = 200
        XCTAssertThrowsError(try ExtensionFrameCodec.decode(from: &badKind))

        var badTopic = valid
        badTopic[badTopic.count - 1] = 0x20
        XCTAssertThrowsError(try ExtensionFrameCodec.decode(from: &badTopic))

        var tooShort = Data([0, 0, 0, 4, 1, 2, 3, 4])
        XCTAssertThrowsError(try ExtensionFrameCodec.decode(from: &tooShort))

        var tooLong = Data([0x7F, 0xFF, 0xFF, 0xFF])
        XCTAssertThrowsError(try ExtensionFrameCodec.decode(from: &tooLong)) { error in
            XCTAssertEqual(error as? ExtensionError, .payloadTooLarge(0x7FFF_FFFF))
        }

        var topicPastEnd = valid
        topicPastEnd[32] = 0
        topicPastEnd[33] = 90
        XCTAssertThrowsError(try ExtensionFrameCodec.decode(from: &topicPastEnd))
    }

    func testOversizedAndBadTopicFramesAreNotEncoded() {
        let big = ExtensionFrame(kind: .event, session: UUID(), sequence: 1, topic: "x",
                                 payload: Data(count: ExtensionWire.maximumFrameBytes))
        XCTAssertThrowsError(try ExtensionFrameCodec.encode(big))
        let spaced = ExtensionFrame(kind: .event, session: UUID(), sequence: 1, topic: "bad topic")
        XCTAssertThrowsError(try ExtensionFrameCodec.encode(spaced))
    }

    func testIdentifiersAndVersions() throws {
        XCTAssertTrue(ExtensionIdentifier("dev.fnsh.notchwho").isWellFormed)
        XCTAssertFalse(ExtensionIdentifier("notchwho").isWellFormed)
        XCTAssertFalse(ExtensionIdentifier("dev..x").isWellFormed)
        XCTAssertFalse(ExtensionIdentifier("dev.fnsh/../x").isWellFormed)
        XCTAssertEqual(ExtensionVersion("1.2"), ExtensionVersion(1, 2, 0))
        XCTAssertNil(ExtensionVersion("1.2.3.4"))
        XCTAssertNil(ExtensionVersion("1.x"))
        XCTAssertNil(ExtensionVersion("-1"))
        XCTAssertLessThan(ExtensionVersion(0, 9, 9), ExtensionVersion(1, 0, 0))
        let json = try ExtensionJSON.encode([ExtensionIdentifier("a.b")])
        XCTAssertEqual(String(decoding: json, as: UTF8.self), #"["a.b"]"#)
        XCTAssertEqual(String(decoding: try ExtensionJSON.encode([ExtensionVersion(1, 2, 3)]), as: UTF8.self), #"["1.2.3"]"#)
    }

    func testManifestExamplesDecodeAndBadOnesDoNot() throws {
        let notchWho = Data("""
        {"id":"dev.fnsh.notchwho","name":"NotchWho","version":"0.1.0","apiVersion":1,"publisher":"fnsh",
         "executionMode":"onDemand","capabilities":["facialRecognition","notchActivity","statusEvents"],
         "permissions":["camera"],"experimental":true,"somethingNew":1}
        """.utf8)
        let manifest = try ExtensionManifest.decode(notchWho)
        XCTAssertEqual(manifest.id, NotchWhoExtension.identifier)
        XCTAssertEqual(manifest.version, ExtensionVersion(0, 1, 0))
        XCTAssertEqual(ExtensionCompatibility.evaluate(manifest: manifest, descriptor: NotchWhoExtension.descriptor,
                                                       hostVersion: ExtensionVersion(1, 0, 0)), .compatible)
        XCTAssertEqual(ExtensionCompatibility.evaluate(manifest: manifest, descriptor: BrowserLiveAudioExtension.descriptor,
                                                       hostVersion: ExtensionVersion(1, 0, 0)), .incompatible(.identifierMismatch))

        XCTAssertThrowsError(try ExtensionManifest.decode(Data(count: ExtensionManifest.maximumFileBytes + 1)))
        XCTAssertThrowsError(try ExtensionManifest.decode(Data("{}".utf8)))
        var bad = manifest
        bad.id = "nope"
        XCTAssertThrowsError(try bad.validate())
        bad = manifest
        bad.capabilities = ["a", "a"]
        XCTAssertThrowsError(try bad.validate())
        bad = manifest
        bad.name = "line\nbreak"
        XCTAssertThrowsError(try bad.validate())
    }

    func testCompatibilityVerdicts() {
        var manifest = ExtensionManifest(id: NotchWhoExtension.identifier, name: "NotchWho", version: ExtensionVersion(0, 0, 9),
                                         publisher: "fnsh", capabilities: [.facialRecognition], permissions: [.camera])
        let descriptor = NotchWhoExtension.descriptor
        let host = ExtensionVersion(1, 0, 0)
        XCTAssertEqual(ExtensionCompatibility.evaluate(manifest: manifest, descriptor: descriptor, hostVersion: host),
                       .updateRequired(.extensionVersionBelowMinimum(ExtensionVersion(0, 1, 0))))
        manifest.version = ExtensionVersion(0, 1, 0)
        manifest.apiVersion = 2
        XCTAssertEqual(ExtensionCompatibility.evaluate(manifest: manifest, descriptor: descriptor, hostVersion: host),
                       .incompatible(.apiVersionTooNew(2)))
        manifest.apiVersion = 1
        manifest.minimumHostVersion = ExtensionVersion(9, 0, 0)
        XCTAssertEqual(ExtensionCompatibility.evaluate(manifest: manifest, descriptor: descriptor, hostVersion: host),
                       .incompatible(.hostVersionBelowMinimum(ExtensionVersion(9, 0, 0))))
    }

    func testEveryLifecycleStateIsReachable() {
        var seen = Set<ExtensionLifecycleState>()
        func state(_ lifecycle: ExtensionLifecycle) -> ExtensionLifecycleState {
            seen.insert(lifecycle.state)
            return lifecycle.state
        }
        XCTAssertEqual(state(.init()), .notInstalled)
        XCTAssertEqual(state(.init(installation: .untrusted, preference: .enabled)), .error)
        XCTAssertEqual(state(.init(installation: .present)), .installed)
        XCTAssertEqual(state(.init(installation: .present, preference: .disabled)), .disabled)
        XCTAssertEqual(state(.init(installation: .present, compatibility: .updateRequired(.apiVersionTooOld(0)),
                                   preference: .enabled)), .updateRequired)
        XCTAssertEqual(state(.init(installation: .present, compatibility: .incompatible(.apiVersionTooNew(9)),
                                   preference: .enabled)), .incompatible)
        XCTAssertEqual(state(.init(installation: .present, preference: .enabled, link: .connecting)), .connecting)
        XCTAssertEqual(state(.init(installation: .present, preference: .enabled, link: .connected)), .connecting)
        XCTAssertEqual(state(.init(installation: .present, preference: .enabled, link: .connected, report: .ready)), .ready)
        XCTAssertEqual(state(.init(installation: .present, preference: .enabled, link: .connected, report: .active)), .active)
        XCTAssertEqual(state(.init(installation: .present, preference: .enabled, link: .connected, report: .suspended)), .suspended)
        XCTAssertEqual(state(.init(installation: .present, preference: .enabled, link: .connected,
                                   report: .permissionRequired)), .permissionRequired)
        XCTAssertEqual(state(.init(installation: .present, preference: .enabled, link: .lost, report: .active)), .disconnected)
        // An on-demand companion that quit when idle is still ready, and stays honest about a missing permission.
        XCTAssertEqual(state(.init(installation: .present, preference: .enabled, link: .idle, report: .active)), .ready)
        XCTAssertEqual(state(.init(installation: .present, preference: .enabled, link: .idle,
                                   report: .permissionRequired)), .permissionRequired)
        XCTAssertEqual(state(.init(installation: .present, preference: .enabled, link: .idle, hasFailure: true)), .error)
        // A disabled extension never looks connected, whatever else is true.
        XCTAssertEqual(state(.init(installation: .present, preference: .disabled, link: .connected, report: .active)), .disabled)
        XCTAssertEqual(seen, Set(ExtensionLifecycleState.allCases))
    }

    func testTypedPayloadsRoundTripAndValidate() throws {
        let levels = AudioLevelsEvent(levels: [0, 0.5, 1, .nan, 7], signal: true)
        XCTAssertEqual(levels.bands, [0, 128, 255, 0, 255])
        let event = try ExtensionEvent(levels)
        XCTAssertEqual(event.topic, "audio.levels")
        XCTAssertLessThan(event.payload.count, 64)
        XCTAssertEqual(try event.decode(AudioLevelsEvent.self), levels)
        XCTAssertThrowsError(try event.decode(NowPlayingEvent.self))
        XCTAssertThrowsError(try ExtensionEvent(AudioLevelsEvent(bands: [], signal: false)))
        XCTAssertThrowsError(try ExtensionEvent(topic: "audio.levels", payload: Data(#"{"bands":[300],"signal":true}"#.utf8))
            .decode(AudioLevelsEvent.self))
        XCTAssertThrowsError(try ExtensionCommand(AudioCaptureCommand(enabled: true, bandCount: 0)))
        XCTAssertThrowsError(try ExtensionCommand(PlaybackCommand(action: .seek)))
        XCTAssertThrowsError(try ExtensionCommand(ExtensionLifecycleCommand(action: .requestPermission)))

        for phase: NotchWhoPhase in [.idle, .searching, .livenessChallenge(.left), .welcome, .authenticationFallback] {
            let sent = NotchWhoPhaseEvent(activity: UUID(), phase: phase)
            XCTAssertEqual(try ExtensionEvent(sent).decode(NotchWhoPhaseEvent.self), sent)
        }
        XCTAssertThrowsError(try ExtensionEvent(topic: "notchwho.phase",
                                                payload: Data(#"{"activity":"\#(UUID())","phase":{"state":"unlockMac"}}"#.utf8))
            .decode(NotchWhoPhaseEvent.self))

        let info = NowPlayingSnapshot(title: "Song", artist: "Artist", album: "", bundleIdentifier: "com.apple.WebKit.GPU",
                                      applicationBundleIdentifier: "com.apple.Safari", playing: true, rate: 1, duration: 200,
                                      elapsed: 12.5, timestamp: Date(timeIntervalSince1970: 1_800_000_000), shuffleMode: nil,
                                      repeatMode: 1, supportedCommands: [0, 1, 2])
        let playing = NowPlayingEvent(info: info, artworkID: "a1b2")
        XCTAssertEqual(try ExtensionEvent(playing).decode(NowPlayingEvent.self), playing)
        var long = info
        long.title = String(repeating: "x", count: 600)
        XCTAssertThrowsError(try ExtensionEvent(NowPlayingEvent(info: long)))
        XCTAssertEqual(NowPlayingSnapshot.clipped(long.title).count, 512)

        let artwork = NowPlayingArtworkEvent(artworkID: "a1b2", data: Data(count: NowPlayingArtworkEvent.maximumBytes))
        let artworkEvent = try ExtensionEvent(artwork)
        let frame = ExtensionFrame(kind: .event, session: UUID(), sequence: 1, topic: artworkEvent.topic, payload: artworkEvent.payload)
        XCTAssertNoThrow(try ExtensionFrameCodec.encode(frame), "The largest artwork must fit one frame.")
        XCTAssertThrowsError(try ExtensionEvent(NowPlayingArtworkEvent(artworkID: "a1b2", data: Data(count: 160_001))))

        let welcome = ExtensionWelcome(session: UUID(), wireVersion: 1,
                                       manifest: ExtensionManifest(id: NotchWhoExtension.identifier, name: "NotchWho",
                                                                   version: ExtensionVersion(0, 1, 0), publisher: "fnsh",
                                                                   capabilities: [.facialRecognition], permissions: [.camera],
                                                                   experimental: true),
                                       status: ExtensionStatusReport(state: .permissionRequired, permissions: [.camera: .notDetermined],
                                                                     detail: "cameraPermission", message: "Allow the camera."))
        let decoded = try ExtensionEvent(welcome).decode(ExtensionWelcome.self)
        XCTAssertEqual(decoded, welcome)
        XCTAssertEqual(decoded.status.status(of: .camera), .notDetermined)
        XCTAssertThrowsError(try ExtensionEvent(ExtensionWelcome(session: ExtensionFrame.noSession, wireVersion: 1,
                                                                 manifest: welcome.manifest, status: welcome.status)))
    }

    func testUnknownEnumValuesFromANewerPeerDoNotBreakDecoding() throws {
        XCTAssertEqual(try ExtensionJSON.decode([ExtensionPermissionStatus].self, from: Data(#"["later"]"#.utf8)), [.unknown])
        XCTAssertEqual(try ExtensionJSON.decode(ExtensionGoodbye.self, from: Data(#"{"reason":"later"}"#.utf8)).reason, .other)
        XCTAssertEqual(try ExtensionJSON.decode(ExtensionRejection.self, from: Data(#"{"code":"later","message":""}"#.utf8)).code, .unknown)
    }

    func testDescriptorsAreWellFormedAndDistinct() {
        let all = [NotchWhoExtension.descriptor, BrowserLiveAudioExtension.descriptor]
        XCTAssertTrue(all.allSatisfy(\.isWellFormed))
        XCTAssertEqual(Set(all.map(\.socketName)).count, all.count)
        XCTAssertEqual(Set(all.map(\.urlScheme)).count, all.count)
        XCTAssertEqual(Set(all.map(\.bundleIdentifier)).count, all.count)
    }

    func testFacialRecognitionKeepsItsWireValueInTheNotchWhoContract() throws {
        XCTAssertEqual(ExtensionCapability.facialRecognition.rawValue, "facialRecognition")
        XCTAssertTrue(ExtensionCapability.facialRecognition.isWellFormed)
        XCTAssertTrue(NotchWhoExtension.descriptor.capabilities.contains(.facialRecognition))
        let decoded = try JSONDecoder().decode([ExtensionCapability].self, from: Data(#"["facialRecognition"]"#.utf8))
        XCTAssertEqual(decoded, [.facialRecognition])
    }
}
