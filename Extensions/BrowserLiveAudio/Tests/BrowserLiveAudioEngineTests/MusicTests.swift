import Foundation
import Testing
@testable import BrowserLiveAudioEngine

/// Carried over from Notchako's own music tests, with the same expectations.
@Suite struct MusicTests {
    private func line(_ json: String) -> Data { Data(json.utf8) }

    @Test func fullUpdateThenDiffMergesAndRemovesKeys() {
        var state: [String: Any] = [:]
        #expect(NowPlayingParser.merge(&state, line: line(
            #"{"type":"data","diff":false,"payload":{"title":"Song","artist":"Band","bundleIdentifier":"com.spotify.client","playing":true}}"#)))
        #expect(NowPlayingParser.merge(&state, line: line(
            #"{"type":"data","diff":true,"payload":{"playing":false,"artist":null}}"#)))
        let info = NowPlayingParser.info(from: state)
        #expect(info?.title == "Song")
        #expect(info?.playing == false)
        #expect(info?.artist == "")
        #expect(info?.appBundleID == "com.spotify.client")
    }

    @Test func badLinesAreIgnored() {
        var state: [String: Any] = ["title": "Keep"]
        #expect(!NowPlayingParser.merge(&state, line: line("not json")))
        #expect(state["title"] as? String == "Keep")
    }

    @Test func nothingPlayingGivesNil() {
        #expect(NowPlayingParser.info(from: [:]) == nil)
        #expect(NowPlayingParser.info(from: ["title": "", "bundleIdentifier": "x"]) == nil)
    }

    @Test func browserAudioUsesTheParentApp() {
        let info = NowPlayingParser.info(from: [
            "title": "Video", "bundleIdentifier": "com.apple.WebKit.GPU",
            "parentApplicationBundleIdentifier": "com.apple.Safari",
        ])
        #expect(info?.appBundleID == "com.apple.Safari")
    }

    @Test func elapsedTicksWhilePlayingAndStopsAtTheEnd() throws {
        let start = Date(timeIntervalSince1970: 1_000)
        var info = try #require(NowPlayingParser.info(from: [
            "title": "A", "bundleIdentifier": "b", "playing": true,
            "elapsedTimeMicros": 10_000_000, "durationMicros": 60_000_000,
            "timestampEpochMicros": 1_000_000_000,
        ]))
        #expect(info.timestamp == start)
        #expect(info.elapsed(at: start.addingTimeInterval(5)) == 15)
        #expect(info.elapsed(at: start.addingTimeInterval(500)) == 60)
        info.playing = false
        #expect(info.elapsed(at: start.addingTimeInterval(5)) == 10)
    }

    @Test func repeatCyclesOffPlaylistOneSong() {
        #expect(NowPlayingParser.nextRepeatMode(after: nil) == 3)
        #expect(NowPlayingParser.nextRepeatMode(after: 1) == 3)
        #expect(NowPlayingParser.nextRepeatMode(after: 3) == 2)
        #expect(NowPlayingParser.nextRepeatMode(after: 2) == 1)
    }

    @Test func bassHitLightsUpTheBassBar() {
        var peaks = [Float](repeating: 1e-4, count: 4)
        var smoothed = [Float](repeating: 0, count: 4)
        var mags = [Float](repeating: 0.0001, count: 512)
        // 48 kHz / 1024 = 46.9 Hz per bin; bins 1...3 are the bass band.
        for i in 1...3 { mags[i] = 10 }
        // A quiet passage first, so every band has a peak to compare with.
        var quiet = [Float](repeating: 0.5, count: 512)
        quiet[0] = 0
        _ = BandAnalyzer.bandLevels(magnitudes: quiet, sampleRate: 48_000, fftSize: 1024, peaks: &peaks, smoothed: &smoothed)
        let levels = BandAnalyzer.bandLevels(magnitudes: mags, sampleRate: 48_000, fftSize: 1024,
                                             peaks: &peaks, smoothed: &smoothed)
        #expect(levels[0] > 0.5)
        #expect(levels[3] < levels[0])
        #expect(levels.allSatisfy { (0...1).contains($0) })
    }
}
