import BrowserLiveAudioContract
import CoreGraphics
import Foundation
import ImageIO
import Security
import Testing
@testable import BrowserLiveAudioEngine

private func fullInfo() -> NowPlayingInfo {
    NowPlayingInfo(title: "Song", artist: "Band", album: "Record", bundleID: "com.apple.WebKit.GPU",
                   appBundleID: "com.apple.Safari", playing: true, rate: 1.5, duration: 200, elapsed: 42,
                   timestamp: Date(timeIntervalSince1970: 1_000), shuffleMode: 3, repeatMode: 2,
                   supportedCommands: [7, 2, 4, 6])
}

/// An image of the given size, encoded with ImageIO. Noise makes it hard to compress.
private func image(width: Int, height: Int, noisy: Bool, type: String = "public.png") -> Data {
    var pixels = [UInt8](repeating: 0, count: width * height * 4)
    var state: UInt32 = 12_345
    for i in stride(from: 0, to: pixels.count, by: 4) {
        state = state &* 1_664_525 &+ 1_013_904_223
        pixels[i] = noisy ? UInt8(truncatingIfNeeded: state >> 24) : 200
        pixels[i + 1] = noisy ? UInt8(truncatingIfNeeded: state >> 16) : 80
        pixels[i + 2] = noisy ? UInt8(truncatingIfNeeded: state >> 8) : 40
        pixels[i + 3] = 255
    }
    let context = CGContext(data: &pixels, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                            space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let image = context.makeImage()!
    let output = NSMutableData()
    let destination = CGImageDestinationCreateWithData(output, type as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, image, nil)
    CGImageDestinationFinalize(destination)
    return output as Data
}

private func pixelSize(_ data: Data) -> (Int, Int)? {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil),
          let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
          let width = properties[kCGImagePropertyPixelWidth] as? Int,
          let height = properties[kCGImagePropertyPixelHeight] as? Int
    else { return nil }
    return (width, height)
}

@Suite struct SnapshotTests {
    @Test func everyFieldIsMapped() throws {
        let snapshot = fullInfo().snapshot
        #expect(snapshot.title == "Song")
        #expect(snapshot.artist == "Band")
        #expect(snapshot.album == "Record")
        #expect(snapshot.bundleIdentifier == "com.apple.WebKit.GPU")
        #expect(snapshot.applicationBundleIdentifier == "com.apple.Safari")
        #expect(snapshot.playing)
        #expect(snapshot.rate == 1.5)
        #expect(snapshot.duration == 200)
        #expect(snapshot.elapsed == 42)
        #expect(snapshot.timestamp == Date(timeIntervalSince1970: 1_000))
        #expect(snapshot.shuffleMode == 3)
        #expect(snapshot.repeatMode == 2)
        #expect(snapshot.supportedCommands == [2, 4, 6, 7])
        try NowPlayingEvent(info: snapshot).validate()
    }

    @Test func missingValuesStayMissing() throws {
        let info = try #require(NowPlayingParser.info(from: ["title": "A", "bundleIdentifier": "b"]))
        let snapshot = info.snapshot
        #expect(snapshot.duration == nil && snapshot.elapsed == nil && snapshot.timestamp == nil)
        #expect(snapshot.shuffleMode == nil && snapshot.repeatMode == nil)
        #expect(snapshot.supportedCommands.isEmpty)
        #expect(snapshot.rate == 1 && !snapshot.playing)
        try NowPlayingEvent(info: snapshot).validate()
    }

    @Test func overLongTextIsClipped() throws {
        var info = fullInfo()
        info.title = String(repeating: "t", count: 600)
        info.artist = String(repeating: "é", count: 513)
        info.album = String(repeating: "a", count: 512)
        info.bundleID = String(repeating: "b", count: 300)
        let snapshot = info.snapshot
        #expect(snapshot.title.count == NowPlayingSnapshot.maximumTextCharacters)
        #expect(snapshot.artist.count == NowPlayingSnapshot.maximumTextCharacters)
        #expect(snapshot.album.count == 512)
        #expect(snapshot.bundleIdentifier.utf8.count == 255)
        try NowPlayingEvent(info: snapshot).validate()
    }

    @Test func oddNumbersAreKeptValid() throws {
        var info = fullInfo()
        info.rate = .nan
        info.elapsed = -3
        info.duration = .infinity
        info.supportedCommands = Set(0..<100)
        let snapshot = info.snapshot
        #expect(snapshot.rate == 1)
        #expect(snapshot.elapsed == nil && snapshot.duration == nil)
        #expect(snapshot.supportedCommands.count == 64)
        info.rate = 500
        #expect(info.snapshot.rate == 64)
        try NowPlayingEvent(info: info.snapshot).validate()
    }

    @Test func browsersAreRecognised() {
        #expect(fullInfo().application == PlayingApplication(bundleIdentifier: "com.apple.Safari"))
        #expect(fullInfo().application.isBrowser)
        #expect(fullInfo().application.browserName == "Safari")
        for id in ["com.google.Chrome", "org.mozilla.firefox", "com.microsoft.edgemac", "company.thebrowser.Browser",
                   "com.brave.Browser", "com.operasoftware.Opera", "com.vivaldi.Vivaldi"] {
            #expect(KnownBrowsers.isBrowser(id), "\(id)")
        }
        #expect(!PlayingApplication(bundleIdentifier: "com.spotify.client").isBrowser)
        #expect(PlayingApplication(bundleIdentifier: "com.spotify.client").browserName == nil)
    }
}

@Suite struct ArtworkTests {
    @Test func largeArtworkIsScaledToFit() throws {
        let original = image(width: 1600, height: 1200, noisy: true)
        #expect(original.count > NowPlayingArtworkEvent.maximumBytes)
        let artwork = try #require(ArtworkEncoder.artwork(from: original))
        #expect(artwork.data.count <= NowPlayingArtworkEvent.maximumBytes)
        let (width, height) = try #require(pixelSize(artwork.data))
        #expect(max(width, height) <= ArtworkEncoder.maximumPixelSize)
        #expect(width > height)
        try artwork.event.validate()
    }

    @Test func artworkAlwaysFitsEvenATightLimit() throws {
        let original = image(width: 900, height: 900, noisy: true)
        for limit in [160_000, 40_000, 8_000] {
            let data = try #require(ArtworkEncoder.encode(original, maximumBytes: limit))
            #expect(data.count <= limit)
        }
        // A limit no image can meet gives nothing rather than something too big.
        #expect(ArtworkEncoder.encode(original, maximumBytes: 10) == nil)
    }

    @Test func smallArtworkIsNotEnlarged() throws {
        let artwork = try #require(ArtworkEncoder.artwork(from: image(width: 64, height: 64, noisy: false, type: "public.jpeg")))
        let (width, height) = try #require(pixelSize(artwork.data))
        #expect(width == 64 && height == 64)
    }

    @Test func identifiersAreStableAndValid() throws {
        let a = image(width: 80, height: 80, noisy: true)
        let b = image(width: 81, height: 80, noisy: true)
        #expect(ArtworkEncoder.identifier(for: a) == ArtworkEncoder.identifier(for: a))
        #expect(ArtworkEncoder.artwork(from: a)?.id == ArtworkEncoder.artwork(from: a)?.id)
        #expect(ArtworkEncoder.identifier(for: a) != ArtworkEncoder.identifier(for: b))
        #expect(ArtworkEncoder.identifier(for: Data()) == ArtworkEncoder.identifier(for: Data()))
        let id = ArtworkEncoder.identifier(for: a)
        try NowPlayingEvent(info: nil, artworkID: id).validate()
        try NowPlayingArtworkEvent(artworkID: id, data: Data([1])).validate()
    }

    @Test func notAnImageGivesNoArtwork() {
        #expect(ArtworkEncoder.artwork(from: Data("hello".utf8)) == nil)
        #expect(ArtworkEncoder.artwork(from: Data()) == nil)
    }
}

@Suite struct AdapterTests {
    @Test func playbackCommandsUseTheAdapterNumbers() {
        #expect(AdapterCommand.arguments(for: PlaybackCommand(action: .togglePlayPause)) == ["send", "2"])
        #expect(AdapterCommand.arguments(for: PlaybackCommand(action: .next)) == ["send", "4"])
        #expect(AdapterCommand.arguments(for: PlaybackCommand(action: .previous)) == ["send", "5"])
        #expect(AdapterCommand.arguments(for: PlaybackCommand(action: .seek, position: 12.5)) == ["seek", "12500000"])
        #expect(AdapterCommand.arguments(for: PlaybackCommand(action: .shuffle, enabled: true)) == ["shuffle", "3"])
        #expect(AdapterCommand.arguments(for: PlaybackCommand(action: .shuffle, enabled: false)) == ["shuffle", "1"])
        for mode in 1...3 {
            #expect(AdapterCommand.arguments(for: PlaybackCommand(action: .repeatMode, mode: mode)) == ["repeat", "\(mode)"])
        }
    }

    @Test func invalidCommandsAreNotSent() {
        #expect(AdapterCommand.arguments(for: PlaybackCommand(action: .seek)) == nil)
        #expect(AdapterCommand.arguments(for: PlaybackCommand(action: .seek, position: -1)) == nil)
        #expect(AdapterCommand.arguments(for: PlaybackCommand(action: .shuffle)) == nil)
        #expect(AdapterCommand.arguments(for: PlaybackCommand(action: .repeatMode, mode: 4)) == nil)
    }

    @Test func theAdapterIsFoundInsideTheApp() {
        let app = FileManager.default.temporaryDirectory.appendingPathComponent("Example.app/Contents")
        let candidates = AdapterResources.candidates(
            resourceURL: app.appendingPathComponent("Resources"),
            frameworksURL: app.appendingPathComponent("Frameworks"),
            executableURL: app.appendingPathComponent("MacOS/Example"))
        #expect(candidates.first == AdapterResources(
            script: app.appendingPathComponent("Resources/mediaremote-adapter.pl"),
            framework: app.appendingPathComponent("Frameworks/MediaRemoteAdapter.framework")))
        #if DEBUG
        // Debug builds then try the development folders, walking up from the executable.
        #expect(candidates[1].script == app.appendingPathComponent("MacOS/Vendor/mediaremote-adapter/bin/mediaremote-adapter.pl"))
        #expect(candidates[1].framework == app.appendingPathComponent("MacOS/build/MediaRemoteAdapter.framework"))
        #expect(candidates.count == 7)
        #else
        // Release builds look inside the app only.
        #expect(candidates.count == 1)
        #endif
    }

    @Test func withoutAnAppOnlyDebugBuildsLookElsewhere() {
        let candidates = AdapterResources.candidates(
            resourceURL: nil, frameworksURL: nil,
            executableURL: FileManager.default.temporaryDirectory.appendingPathComponent("tool/BrowserLiveAudio"))
        #if DEBUG
        #expect(candidates.count == 6)
        #else
        #expect(candidates.isEmpty)
        #endif
    }

    @Test func theHelperGetsAFixedMinimalEnvironment() {
        #expect(AdapterLaunch.minimalEnvironment == ["PATH": "/usr/bin:/bin"])
        let launch = AdapterLaunch(executableURL: AdapterResources.perl, arguments: [])
        #expect(launch.environment == AdapterLaunch.minimalEnvironment)
    }

    /// The real process wrapper replaces the environment instead of adding to it.
    @Test func nothingIsInheritedFromThisProcess() async throws {
        let names = ["PERL5LIB", "PERL5OPT", "PERLLIB", "DYLD_INSERT_LIBRARIES", "DYLD_LIBRARY_PATH"]
        for name in names { setenv(name, "/tmp/injected", 1) }
        defer { for name in names { unsetenv(name) } }
        let output = Collector<Data>()
        let ended = Collector<Bool>()
        let process = FoundationAdapterProcess(AdapterLaunch(
            executableURL: URL(fileURLWithPath: "/usr/bin/env"), arguments: [],
            output: { output.append($0) }, termination: { ended.append(true) }))
        try process.run()
        process.waitUntilExit()
        #expect(await eventually { output.values.last?.isEmpty == true })
        let text = String(decoding: output.values.reduce(Data(), +), as: UTF8.self)
        #expect(text.split(separator: "\n").sorted() == ["PATH=/usr/bin:/bin"])
    }

    @Test func theLookupNeedsBothFiles() {
        #expect(AdapterResources.locate(fileExists: { _ in false }) == nil)
        let found = AdapterResources.locate(fileExists: { _ in true })
        #expect(found?.script.lastPathComponent == "mediaremote-adapter.pl")
        #expect(found?.framework.lastPathComponent == "MediaRemoteAdapter.framework")
    }
}

@Suite struct NowPlayingMonitorTests {
    private let callbacks = DispatchQueue(label: "now-playing-tests")

    private func monitor(_ fakes: FakeAdapterFactory, integrity: FakeIntegrity = FakeIntegrity(),
                         restartDelay: TimeInterval = 0.05) -> NowPlayingMonitor {
        NowPlayingMonitor(resources: fakeResources, processFactory: fakes.factory, integrity: integrity,
                          callbackQueue: callbacks, restartDelay: restartDelay)
    }

    @Test func streamingRunsTheAdapterAsBefore() throws {
        let fakes = FakeAdapterFactory()
        let monitor = monitor(fakes)
        monitor.start { _ in }
        defer { monitor.stop() }
        let stream = try #require(fakes.streams.first)
        #expect(stream.ran)
        #expect(stream.launch.executableURL.path == "/usr/bin/perl")
        #expect(stream.launch.arguments == [fakeResources.script.path, fakeResources.framework.path,
                                            "stream", "--micros", "--debounce=50"])
        #expect(stream.launch.environment == ["PATH": "/usr/bin:/bin"])
    }

    @Test func theAppIsCheckedBeforeEveryStart() async throws {
        let fakes = FakeAdapterFactory()
        let integrity = FakeIntegrity()
        let monitor = monitor(fakes, integrity: integrity)
        monitor.start { _ in }
        defer { monitor.stop() }
        #expect(integrity.checks == 1)
        try #require(fakes.streams.first).crash()
        #expect(await eventually { fakes.streams.count == 2 })
        #expect(integrity.checks == 2)
    }

    @Test func aFailedSignatureCheckStartsNothingAndIsReported() async throws {
        let fakes = FakeAdapterFactory()
        let monitor = monitor(fakes, integrity: FakeIntegrity(.invalid(-67054)))
        let problems = Collector<NowPlayingProblem>()
        monitor.start({ _ in }, problem: { problems.append($0) })
        monitor.send(PlaybackCommand(action: .next))
        #expect(await eventually { problems.values.count == 2 })
        await settle(0.2)
        #expect(fakes.processes.isEmpty)
        #expect(problems.values == [.untrustedApp(-67054), .untrustedApp(-67054)])
        monitor.stop()
    }

    @Test func anUnsignedDevelopmentBuildStillRuns() throws {
        let fakes = FakeAdapterFactory()
        let monitor = monitor(fakes, integrity: FakeIntegrity(.unsignedDevelopmentBuild))
        monitor.start { _ in }
        defer { monitor.stop() }
        #expect(try #require(fakes.streams.first).ran)
    }

    @Test func linesBecomeUpdatesAndMalformedOnesAreSkipped() async throws {
        let fakes = FakeAdapterFactory()
        let monitor = monitor(fakes)
        let updates = Collector<NowPlayingUpdate>()
        monitor.start { updates.append($0) }
        defer { monitor.stop() }
        let stream = try #require(fakes.streams.first)
        stream.emit(#"{"type":"data","diff":false,"payload":{"title":"Song","bundleIdentifier":"com.google.Chrome","playing":true,"durationMicros":180000000}}"# + "\n")
        stream.emit("not json\n{\"broken\": \n")
        // A line split across two reads.
        stream.emit(#"{"type":"data","diff":true,"payl"#)
        stream.emit(#"oad":{"playing":false}}"# + "\n")
        #expect(await eventually { updates.values.count == 2 })
        await settle(0.1)
        #expect(updates.values.count == 2)
        let first = try #require(updates.values.first?.info)
        #expect(first.title == "Song" && first.playing && first.duration == 180)
        #expect(updates.values.first?.application?.browserName == "Chrome")
        #expect(updates.values.last?.info?.playing == false)
        #expect(updates.values.last?.event.info?.title == "Song")
    }

    @Test func nothingPlayingIsReported() async throws {
        let fakes = FakeAdapterFactory()
        let monitor = monitor(fakes)
        let updates = Collector<NowPlayingUpdate>()
        monitor.start { updates.append($0) }
        defer { monitor.stop() }
        try #require(fakes.streams.first).emit(#"{"type":"data","diff":false,"payload":{}}"# + "\n")
        #expect(await eventually { updates.values.count == 1 })
        #expect(updates.values.first?.info == nil)
        #expect(updates.values.first?.event == NowPlayingEvent(info: nil))
    }

    @Test func artworkIsSentOnceWhenItChanges() async throws {
        let fakes = FakeAdapterFactory()
        let monitor = monitor(fakes)
        let updates = Collector<NowPlayingUpdate>()
        monitor.start { updates.append($0) }
        defer { monitor.stop() }
        let stream = try #require(fakes.streams.first)
        let art = image(width: 600, height: 600, noisy: true).base64EncodedString()
        stream.emit(#"{"type":"data","diff":false,"payload":{"title":"A","bundleIdentifier":"b","artworkData":"\#(art)"}}"# + "\n")
        stream.emit(#"{"type":"data","diff":true,"payload":{"playing":true}}"# + "\n")
        stream.emit(#"{"type":"data","diff":true,"payload":{"artworkData":null}}"# + "\n")
        #expect(await eventually { updates.values.count == 3 })
        let values = updates.values
        let artwork = try #require(values[0].artwork)
        #expect(artwork.data.count <= NowPlayingArtworkEvent.maximumBytes)
        #expect(values[0].artworkID == artwork.id)
        #expect(values[1].artwork == nil && values[1].artworkID == artwork.id)
        #expect(values[2].artwork == nil && values[2].artworkID == nil)
        try values[0].event.validate()
        try artwork.event.validate()
    }

    @Test func theAdapterIsRestartedWhenItEnds() async throws {
        let fakes = FakeAdapterFactory()
        let monitor = monitor(fakes)
        let updates = Collector<NowPlayingUpdate>()
        monitor.start { updates.append($0) }
        defer { monitor.stop() }
        let first = try #require(fakes.streams.first)
        first.emit(#"{"type":"data","diff":false,"payload":{"title":"Half"#)
        first.crash()
        #expect(await eventually { fakes.streams.count == 2 })
        let second = fakes.streams[1]
        #expect(second.ran)
        // The new process starts from a clean state; the half line is gone.
        second.emit(#"{"type":"data","diff":false,"payload":{"title":"Next","bundleIdentifier":"b"}}"# + "\n")
        #expect(await eventually { updates.values.count == 1 })
        #expect(updates.values.first?.info?.title == "Next")
        // Output from the old process is ignored.
        first.emit(#"{"type":"data","diff":false,"payload":{"title":"Old","bundleIdentifier":"b"}}"# + "\n")
        await settle(0.1)
        #expect(updates.values.count == 1)
    }

    @Test func stopEndsTheAdapterForGood() async throws {
        let fakes = FakeAdapterFactory()
        let monitor = monitor(fakes)
        let updates = Collector<NowPlayingUpdate>()
        monitor.start { updates.append($0) }
        let stream = try #require(fakes.streams.first)
        monitor.stop()
        #expect(stream.terminated)
        stream.emit(#"{"type":"data","diff":false,"payload":{"title":"Late","bundleIdentifier":"b"}}"# + "\n")
        await settle(0.2)
        #expect(fakes.streams.count == 1)
        #expect(updates.values.isEmpty)
    }

    @Test func startingAgainAfterStopUsesOneProcess() async throws {
        let fakes = FakeAdapterFactory()
        let monitor = monitor(fakes, restartDelay: 0.05)
        monitor.start { _ in }
        monitor.stop()
        monitor.start { _ in }
        defer { monitor.stop() }
        await settle(0.2)
        #expect(fakes.streams.count == 2)
        #expect(fakes.streams[0].terminated && !fakes.streams[1].terminated)
    }

    @Test func commandsRunTheAdapterOnce() async throws {
        let fakes = FakeAdapterFactory()
        let monitor = monitor(fakes)
        monitor.send(PlaybackCommand(action: .seek, position: 3))
        monitor.send(PlaybackCommand(action: .repeatMode, mode: 9))   // invalid: ignored
        #expect(await eventually { fakes.processes.first?.waited == true })
        await settle(0.1)
        #expect(fakes.processes.count == 1)
        let command = fakes.processes[0]
        #expect(command.ran)
        #expect(command.launch.executableURL.path == "/usr/bin/perl")
        #expect(command.launch.arguments == [fakeResources.script.path, fakeResources.framework.path, "seek", "3000000"])
        #expect(command.launch.output == nil)
        #expect(command.launch.environment == ["PATH": "/usr/bin:/bin"])
    }

    @Test func withoutTheAdapterNothingRuns() async {
        let fakes = FakeAdapterFactory()
        let monitor = NowPlayingMonitor(resources: nil, processFactory: fakes.factory, integrity: FakeIntegrity(),
                                        callbackQueue: callbacks)
        #expect(!monitor.isAvailable)
        monitor.start { _ in }
        monitor.send(PlaybackCommand(action: .next))
        await settle(0.1)
        #expect(fakes.processes.isEmpty)
        monitor.stop()
    }
}

@Suite struct SignatureCheckTests {
    @Test func onlyDebugBuildsAcceptAnAppThatWasNeverSigned() {
        for status in [errSecCSUnsigned, errSecCSResourcesNotFound, errSecCSResourcesNotSealed, errSecCSBadBundleFormat] {
            #expect(BundleSignatureCheck.verdict(for: status, allowsUnsigned: true) == .unsignedDevelopmentBuild)
            #expect(BundleSignatureCheck.verdict(for: status, allowsUnsigned: false) == .invalid(status))
        }
    }

    @Test func aChangedAppIsRefusedEvenInDebugBuilds() {
        for status in [errSecCSBadResource, errSecCSSignatureFailed, errSecCSResourcesInvalid] {
            #expect(BundleSignatureCheck.verdict(for: status, allowsUnsigned: true) == .invalid(status))
        }
        #expect(BundleSignatureCheck.verdict(for: errSecSuccess, allowsUnsigned: false) == .valid)
    }

    @Test func theRealCheckReadsNestedCodeStrictly() {
        let flags = BundleSignatureCheck.flags.rawValue
        #expect(flags & kSecCSCheckNestedCode != 0)
        #expect(flags & kSecCSStrictValidate != 0)
    }

    /// A signed system app passes; an app folder with nothing signed in it does not.
    @Test func theRealCheckOnDisk() throws {
        let calculator = URL(fileURLWithPath: "/System/Applications/Calculator.app")
        if FileManager.default.fileExists(atPath: calculator.path) {
            #expect(BundleSignatureCheck.validate(calculator) == errSecSuccess)
        }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("bla-unsigned-\(UUID().uuidString)")
        let app = folder.appendingPathComponent("Example.app/Contents/MacOS", isDirectory: true)
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data("#!/bin/sh\n".utf8).write(to: app.appendingPathComponent("Example"))
        let status = BundleSignatureCheck.validate(folder.appendingPathComponent("Example.app"))
        #expect(status != errSecSuccess)
        #expect(BundleSignatureCheck.verdict(for: status, allowsUnsigned: false) == .invalid(status))
    }
}
