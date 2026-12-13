import CoreAudio
import Foundation
import Testing
@testable import BrowserLiveAudioEngine

@Suite struct CaptureTests {
    private let callbacks = DispatchQueue(label: "capture-tests")

    private func monitor(_ hardware: AudioHardwareAccess) -> (AudioLevelMonitor, Collector<AudioLevels>, Collector<AudioLevelMonitor.State>) {
        let monitor = AudioLevelMonitor(hardware: hardware, callbackQueue: callbacks)
        let levels = Collector<AudioLevels>()
        let states = Collector<AudioLevelMonitor.State>()
        monitor.onLevels = { levels.append($0) }
        monitor.onStateChange = { states.append($0) }
        return (monitor, levels, states)
    }

    @Test func theTapIsSetUpAsBefore() throws {
        let hardware = FakeAudioHardware()
        let (monitor, _, _) = monitor(hardware)
        monitor.start(bandCount: 4, maximumRate: 60)
        defer { monitor.stop() }

        let tap = try #require(hardware.taps.first)
        #expect(tap.isPrivate)
        #expect(tap.muteBehavior == .unmuted)
        #expect(tap.isMixdown && !tap.isMono)
        #expect(tap.isExclusive && tap.processes.isEmpty)   // every process, none excluded

        let aggregate = try #require(hardware.aggregates.first)
        #expect(aggregate[kAudioAggregateDeviceNameKey] as? String == "Notchako Visualizer")
        #expect(aggregate[kAudioAggregateDeviceIsPrivateKey] as? Bool == true)
        #expect(aggregate[kAudioAggregateDeviceIsStackedKey] as? Bool == false)
        #expect(aggregate[kAudioAggregateDeviceTapAutoStartKey] as? Bool == true)
        #expect(aggregate[kAudioAggregateDeviceMainSubDeviceKey] as? String == "fake-output")
        let taps = try #require(aggregate[kAudioAggregateDeviceTapListKey] as? [[String: Any]])
        #expect(taps.first?[kAudioSubTapUIDKey] as? String == tap.uuid.uuidString)
        #expect(taps.first?[kAudioSubTapDriftCompensationKey] as? Bool == true)
        let devices = try #require(aggregate[kAudioAggregateDeviceSubDeviceListKey] as? [[String: Any]])
        #expect(devices.first?[kAudioSubDeviceUIDKey] as? String == "fake-output")
        #expect(monitor.state == .running)
    }

    @Test func stopReleasesEverythingAtOnce() {
        let hardware = FakeAudioHardware()
        let (monitor, levels, states) = monitor(hardware)
        monitor.start(bandCount: 4, maximumRate: 60)
        #expect(hardware.live == (1, 1, 1))
        monitor.stop()
        // Released before stop() returns, in reverse order of creation.
        #expect(hardware.live == (0, 0, 0))
        #expect(Array(hardware.calls.suffix(3)) == [.stopIO, .destroyAggregate, .destroyTap])
        #expect(monitor.state == .stopped)
        #expect(!hardware.push(stereo(sine(440, count: 4096))))
        Thread.sleep(forTimeInterval: 0.1)
        callbacks.sync {}
        #expect(levels.values.isEmpty)
        #expect(states.values == [.running, .stopped])
    }

    @Test func startingTwiceKeepsOneTap() {
        let hardware = FakeAudioHardware()
        let (monitor, _, _) = monitor(hardware)
        monitor.start(bandCount: 4, maximumRate: 60)
        monitor.start(bandCount: 8, maximumRate: 30)
        #expect(hardware.live == (1, 1, 1))
        monitor.stop()
        monitor.stop()
        #expect(hardware.live == (0, 0, 0))
    }

    @Test func aFailedAggregateReleasesTheTap() {
        let hardware = FakeAudioHardware()
        hardware.failAggregate = -50
        let (monitor, _, _) = monitor(hardware)
        monitor.start(bandCount: 4, maximumRate: 60)
        #expect(hardware.live == (0, 0, 0))
        #expect(monitor.state == .failed(reason: "createAggregateDevice failed (-50)"))
    }

    @Test func aFailedIOProcReleasesEverything() {
        let hardware = FakeAudioHardware()
        hardware.failIO = -1
        let (monitor, _, _) = monitor(hardware)
        monitor.start(bandCount: 4, maximumRate: 60)
        #expect(hardware.live == (0, 0, 0))
        #expect(monitor.state == .failed(reason: "startDevice failed (-1)"))
        hardware.failIO = nil
        monitor.start(bandCount: 4, maximumRate: 60)
        #expect(monitor.state == .running)
        monitor.stop()
    }

    @Test func aRefusedTapReportsPermission() {
        let hardware = FakeAudioHardware()
        hardware.failTap = kAudioDevicePermissionsError
        let (monitor, _, states) = monitor(hardware)
        monitor.start(bandCount: 4, maximumRate: 60)
        #expect(monitor.state == .permissionDenied)
        #expect(hardware.live == (0, 0, 0))
        callbacks.sync {}
        #expect(states.values == [.permissionDenied])
        monitor.stop()
        #expect(monitor.state == .stopped)
    }

    @Test func samplesFlowThroughTheRealAnalysis() async {
        let hardware = FakeAudioHardware()
        let (monitor, levels, _) = monitor(hardware)
        monitor.start(bandCount: 4, maximumRate: 60)
        defer { monitor.stop() }
        // Noise, then a bass tone, a buffer at a time.
        let signal = noise(count: 1024 * 8) + sine(80, count: 1024 * 8)
        for chunk in stride(from: 0, to: signal.count, by: 512) {
            hardware.push(stereo(Array(signal[chunk..<chunk + 512])))
            if chunk % 4096 == 0 { await settle(0.02) }
        }
        #expect(await eventually { levels.values.contains { $0.signal } })
        #expect(await eventually {
            guard let last = levels.values.last else { return false }
            return last.levels.count == 4 && last.levels.firstIndex(of: last.levels.max()!) == 0
        })
    }

    @Test func silenceIsReportedAsNoSignal() async {
        let hardware = FakeAudioHardware()
        let (monitor, levels, _) = monitor(hardware)
        monitor.start(bandCount: 6, maximumRate: 60)
        defer { monitor.stop() }
        hardware.push(stereo([Float](repeating: 0, count: 4096)))
        #expect(await eventually { !levels.values.isEmpty })
        #expect(levels.values.allSatisfy { !$0.signal && $0.levels == [Float](repeating: 0, count: 6) })
    }

    @Test func theNewestLevelsWinAndTheRateHolds() async {
        let hardware = FakeAudioHardware()
        let (monitor, levels, _) = monitor(hardware)
        monitor.start(bandCount: 4, maximumRate: 4)
        defer { monitor.stop() }
        // 80 windows at once; at 4 per second only the first and the newest go out.
        let signal = noise(count: 512 * 81, amplitude: 0.5, seed: 7)
        hardware.push(stereo(signal))
        let expected = BandAnalyzer(bandCount: 4)
        var last: [Float] = []
        signal.withUnsafeBufferPointer { pointer in
            expected.consume(pointer.baseAddress!, frames: signal.count, channels: 1, sampleRate: 48_000) { l, _ in last = l }
        }
        #expect(await eventually { levels.values.count == 2 })
        await settle(0.4)
        #expect(levels.values.count == 2)
        #expect(levels.values.last?.levels == last)
    }

    #if DEBUG
    @Test func theSyntheticSourceMovesTheBarsWithoutPermission() async {
        let hardware = SyntheticAudioHardware()
        let (monitor, levels, states) = monitor(hardware)
        monitor.start(bandCount: 4, maximumRate: 30)
        #expect(await eventually { levels.values.count >= 5 })
        #expect(levels.values.contains { $0.signal && $0.levels.contains { $0 > 0.3 } })
        monitor.stop()
        #expect(hardware.live == SyntheticAudioHardware.Counts())
        callbacks.sync {}
        #expect(states.values == [.running, .stopped])
    }

    @Test func theSyntheticSourceCanBeDrivenByHand() async {
        let hardware = SyntheticAudioHardware(automatic: false)
        let (monitor, levels, _) = monitor(hardware)
        monitor.start(bandCount: 4, maximumRate: 60)
        defer { monitor.stop() }
        hardware.push(stereo(sine(5000, count: 4096)))
        #expect(await eventually { levels.values.last?.signal == true })
    }
    #endif
}
