import BrowserLiveAudioContract
import Foundation
import Testing
@testable import BrowserLiveAudioEngine

@Suite struct BandLayoutTests {
    @Test func fourBandsKeepTheClassicEdges() {
        #expect(BandLayout.edges(bandCount: 4) == [40, 160, 600, 2500, 9000])
        #expect(BandAnalyzer(bandCount: 4).edges == [40, 160, 600, 2500, 9000])
    }

    @Test func otherCountsSpanTheSameRangeOnALogScale() {
        for count in BandLayout.bandCounts {
            let edges = BandLayout.edges(bandCount: count)
            #expect(edges.count == count + 1)
            #expect(edges.first == 40)
            #expect(edges.last == 9000)
            #expect(zip(edges, edges.dropFirst()).allSatisfy { $0 < $1 })
            if count != 4 {
                // Equal ratios between neighbouring edges.
                let ratios = zip(edges, edges.dropFirst()).map { $1 / $0 }
                #expect(ratios.allSatisfy { abs($0 - ratios[0]) < 0.001 })
            }
        }
        #expect(BandLayout.edges(bandCount: 2) == [40, 600, 9000])
    }

    @Test func countsOutsideTheRangeAreClamped() {
        #expect(BandLayout.edges(bandCount: 0).count == 2)
        #expect(BandLayout.edges(bandCount: 99).count == 17)
    }
}

@Suite struct AnalysisTests {
    /// Runs `samples` through the real FFT path; returns every emitted reading.
    private func analyse(_ analyzer: BandAnalyzer, _ samples: [Float], channels: Int = 1)
        -> [(levels: [Float], audible: Bool)] {
        var out: [(levels: [Float], audible: Bool)] = []
        samples.withUnsafeBufferPointer { pointer in
            analyzer.consume(pointer.baseAddress!, frames: samples.count / channels, channels: channels,
                             sampleRate: 48_000) { out.append(($0, $1)) }
        }
        return out
    }

    /// Noise first so every band has a peak to compare with, then the sine.
    private func levels(bandCount: Int, frequency: Float) -> [Float] {
        let analyzer = BandAnalyzer(bandCount: bandCount)
        _ = analyse(analyzer, noise(count: 1024 * 8))
        return analyse(analyzer, sine(frequency, count: 1024 * 6)).last!.levels
    }

    private func centre(_ edges: [Float], _ band: Int) -> Float { sqrt(edges[band] * edges[band + 1]) }

    @Test func aSineInEachBandLightsThatBand() {
        let edges = BandLayout.edges(bandCount: 4)
        for band in 0..<4 {
            let levels = levels(bandCount: 4, frequency: centre(edges, band))
            #expect(levels.firstIndex(of: levels.max()!) == band, "band \(band): \(levels)")
            #expect(levels[band] > 0.5)
            #expect(levels.allSatisfy { (0...1).contains($0) })
        }
    }

    @Test func otherBandCountsLightTheRightBand() {
        // At 47 Hz per FFT bin the lowest bands of large counts share bins,
        // so only bands wide enough to stand alone are checked.
        for count in [1, 2, 3, 6, 8, 12, 16] {
            let edges = BandLayout.edges(bandCount: count)
            for band in 0..<count where edges[band] >= 300 || count <= 3 {
                let levels = levels(bandCount: count, frequency: centre(edges, band))
                #expect(levels.count == count)
                #expect(levels.firstIndex(of: levels.max()!) == band, "\(count) bands, band \(band): \(levels)")
            }
        }
    }

    @Test func onlyTheFirstChannelIsAnalysed() {
        let analyzer = BandAnalyzer(bandCount: 4)
        let left = sine(1200, count: 1024 * 4)
        let interleaved = left.flatMap { sample -> [Float] in [sample, 0.9] }
        let stereoReadings = analyse(analyzer, interleaved, channels: 2)
        let mono = BandAnalyzer(bandCount: 4)
        let monoReadings = analyse(mono, left)
        #expect(stereoReadings.map { $0.levels } == monoReadings.map { $0.levels })
    }

    @Test func windowsOverlapByHalf() {
        let analyzer = BandAnalyzer(bandCount: 4)
        // 1024 samples fill the first window; each further 512 fill another.
        #expect(analyse(analyzer, [Float](repeating: 0, count: 1023)).count == 0)
        #expect(analyse(analyzer, [0]).count == 1)
        #expect(analyse(analyzer, [Float](repeating: 0, count: 512 * 3)).count == 3)
    }

    @Test func silenceGivesNoSignalAndNoLevels() {
        let readings = analyse(BandAnalyzer(bandCount: 4), [Float](repeating: 0, count: 1024 * 4))
        #expect(!readings.isEmpty)
        #expect(readings.allSatisfy { !$0.audible && $0.levels == [0, 0, 0, 0] })
    }

    @Test func soundIsAudible() {
        let readings = analyse(BandAnalyzer(bandCount: 4), sine(440, count: 1024 * 2))
        #expect(readings.allSatisfy { $0.audible })
    }

    @Test func attackIsFastAndReleaseIsSlow() {
        var peaks = [Float](repeating: 1, count: 1)
        var smoothed = [Float](repeating: 0, count: 1)
        let loud = [Float](repeating: 1, count: 512)
        let quiet = [Float](repeating: 0, count: 512)
        let edges: [Float] = [40, 9000]
        let up = BandAnalyzer.bandLevels(magnitudes: loud, sampleRate: 48_000, fftSize: 1024, edges: edges,
                                         peaks: &peaks, smoothed: &smoothed)[0]
        #expect(abs(up - 0.65) < 0.0001)
        let down = BandAnalyzer.bandLevels(magnitudes: quiet, sampleRate: 48_000, fftSize: 1024, edges: edges,
                                           peaks: &peaks, smoothed: &smoothed)[0]
        #expect(abs(down - 0.65 * (1 - 0.18)) < 0.0001)
    }

    @Test func resetForgetsTheWindow() {
        let analyzer = BandAnalyzer(bandCount: 4)
        _ = analyse(analyzer, sine(440, count: 1000))
        analyzer.reset()
        #expect(analyse(analyzer, [Float](repeating: 0, count: 1024)).allSatisfy { $0.levels == [0, 0, 0, 0] })
    }
}

@Suite struct ThrottleTests {
    private func reading(_ value: Float, signal: Bool = true) -> AudioLevels {
        AudioLevels(levels: [value, value, value, value], signal: signal)
    }

    @Test func levelsAreQuantisedToBytes() {
        let levels = AudioLevels(levels: [0, 0.5, 1, 1.7, -1, .nan], signal: true)
        #expect(levels.bands == [0, 128, 255, 255, 0, 0])
        #expect(levels.event == AudioLevelsEvent(bands: [0, 128, 255, 255, 0, 0], signal: true))
        #expect((try? levels.event.validate()) != nil)
    }

    @Test func theFirstReadingGoesOutAtOnce() {
        var throttle = LevelThrottle(maximumRate: 10)
        #expect(throttle.offer(reading(0.5), at: 100) == .deliver(reading(0.5)))
    }

    @Test func theLatestValueWins() {
        var throttle = LevelThrottle(maximumRate: 10)
        _ = throttle.offer(reading(0.1), at: 100)
        guard case .flush(let delay) = throttle.offer(reading(0.2), at: 100.01) else {
            Issue.record("expected a flush")
            return
        }
        #expect(abs(delay - 0.09) < 0.0001)
        #expect(throttle.pending == reading(0.2))
        #expect(throttle.offer(reading(0.3), at: 100.02) == .none)
        #expect(throttle.offer(reading(0.4), at: 100.05) == .none)
        #expect(throttle.flush(at: 100.1) == reading(0.4))
        #expect(throttle.flush(at: 100.2) == nil)
    }

    @Test func neverMoreThanTheRequestedRate() {
        for rate in [1, 5, 30, 60] {
            var throttle = LevelThrottle(maximumRate: rate)
            var deliveries: [TimeInterval] = []
            var flushAt: TimeInterval?
            // Readings every 5 ms for two seconds, all different.
            for step in 0..<400 {
                let now = Double(step) * 0.005
                if let due = flushAt, now >= due {
                    flushAt = nil
                    if throttle.flush(at: now) != nil { deliveries.append(now) }
                }
                switch throttle.offer(reading(Float(step % 200) / 200), at: now) {
                case .deliver: deliveries.append(now)
                case .flush(let delay): flushAt = now + delay
                case .none: break
                }
            }
            let gaps = zip(deliveries, deliveries.dropFirst()).map { $1 - $0 }
            #expect(gaps.allSatisfy { $0 >= 1 / Double(rate) - 0.000001 }, "rate \(rate)")
            #expect(deliveries.count <= rate * 2 + 1, "rate \(rate): \(deliveries.count)")
            #expect(deliveries.count >= rate, "rate \(rate): \(deliveries.count)")
        }
    }

    @Test func unchangedLevelsAreNotSentAgain() {
        var throttle = LevelThrottle(maximumRate: 10)
        _ = throttle.offer(reading(0, signal: false), at: 0)
        #expect(throttle.offer(reading(0, signal: false), at: 1) == .none)
        // A change below one step of 1/255 is the same message.
        #expect(throttle.offer(reading(0.001, signal: false), at: 2) == .none)
        #expect(throttle.offer(reading(0, signal: true), at: 3) == .deliver(reading(0, signal: true)))
    }

    @Test func aRepeatOfTheSentValueCancelsAWaitingOne() {
        var throttle = LevelThrottle(maximumRate: 10)
        _ = throttle.offer(reading(0.1), at: 0)
        _ = throttle.offer(reading(0.2), at: 0.01)
        _ = throttle.offer(reading(0.1), at: 0.02)
        #expect(throttle.flush(at: 0.1) == nil)
    }

    @Test func ratesAreClamped() {
        #expect(LevelThrottle(maximumRate: 0).interval == 1)
        #expect(abs(LevelThrottle(maximumRate: 500).interval - 1.0 / 60) < 1e-9)
    }
}
