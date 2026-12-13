import CoreAudio
import Foundation
import os

/// Listens to the Mac's audio output (a Core Audio "process tap") and reports
/// a few bouncing levels, bass first.
///
/// Audio is analysed in memory and thrown away immediately: nothing is
/// recorded, saved or kept beyond the current FFT window. The tap exists only
/// between `start` and `stop`; `stop` releases the IO proc, the aggregate
/// device and the tap before it returns.
public final class AudioLevelMonitor: @unchecked Sendable {
    public enum State: Equatable, Sendable {
        case stopped
        case running
        /// macOS refused system audio capture. It may also refuse silently, by
        /// delivering silence; then the state stays `running` and `signal` is false.
        case permissionDenied
        case failed(reason: String)
    }

    /// Used when the tap does not report its format.
    public static let defaultSampleRate: Float = 48_000
    /// How long after the last audible window `signal` stays true.
    public static let signalHold: TimeInterval = 1.0

    /// Called on the callback queue with the newest levels, at most
    /// `maximumRate` times a second. A slow reader only ever gets the latest.
    public var onLevels: (@Sendable (AudioLevels) -> Void)? {
        get { callbacks.withLock { $0.levels } }
        set { callbacks.withLock { $0.levels = newValue } }
    }

    /// Called on the callback queue whenever `state` changes.
    public var onStateChange: (@Sendable (State) -> Void)? {
        get { callbacks.withLock { $0.state } }
        set { callbacks.withLock { $0.state = newValue } }
    }

    public var state: State { shared.withLock { $0.state } }

    private struct Callbacks {
        var levels: (@Sendable (AudioLevels) -> Void)?
        var state: (@Sendable (State) -> Void)?
    }

    private struct Shared {
        var state = State.stopped
        /// Latest levels waiting for the callback queue (latest value wins).
        var mailbox: AudioLevels?
        var deliveryScheduled = false
    }

    private let hardware: AudioHardwareAccess
    private let callbackQueue: DispatchQueue
    private let now: @Sendable () -> TimeInterval
    private let queue = DispatchQueue(label: "notchako.audiotap", qos: .userInteractive)
    private let queueKey = DispatchSpecificKey<Bool>()
    private let callbacks = OSAllocatedUnfairLock(initialState: Callbacks())
    private let shared = OSAllocatedUnfairLock(initialState: Shared())
    private let log = Logger(subsystem: "dev.fnsh.notchako.audio", category: "capture")

    // Owned by `queue`.
    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var io: AudioIOHandle?
    private var running = false
    private var sampleRate = AudioLevelMonitor.defaultSampleRate
    private var analyzer = BandAnalyzer(bandCount: 4)
    private var throttle = LevelThrottle(maximumRate: 60)
    private var lastAudible = -TimeInterval.infinity
    private var generation = 0

    /// - Parameters:
    ///   - hardware: Core Audio, or a stand-in.
    ///   - callbackQueue: where `onLevels` and `onStateChange` run.
    ///   - now: a monotonic clock in seconds (tests pass their own).
    public init(hardware: AudioHardwareAccess = CoreAudioHardware(), callbackQueue: DispatchQueue = .main,
                now: @escaping @Sendable () -> TimeInterval = { Double(DispatchTime.now().uptimeNanoseconds) / 1e9 }) {
        self.hardware = hardware
        self.callbackQueue = callbackQueue
        self.now = now
        queue.setSpecific(key: queueKey, value: true)
    }

    deinit {
        if running { releaseTap() }
    }

    /// Starts capture, or changes the band count and rate if it already runs.
    /// Counts outside 1…16 and rates outside 1…60 are clamped.
    public func start(bandCount: Int, maximumRate: Int) {
        onQueue {
            let bands = min(max(bandCount, BandLayout.bandCounts.lowerBound), BandLayout.bandCounts.upperBound)
            if analyzer.bandCount != bands { analyzer = BandAnalyzer(bandCount: bands) }
            throttle = LevelThrottle(maximumRate: maximumRate)
            generation += 1
            if !running { startTap() }
        }
    }

    /// Stops capture and releases every Core Audio object before returning.
    /// No levels are delivered after this.
    public func stop() {
        onQueue {
            generation += 1
            if running { releaseTap() }
            setState(.stopped)
        }
    }

    /// The aggregate device that carries the tap. Private, so it never shows
    /// up in Sound settings, and tied to the current output device.
    static func aggregateDescription(tapUUID: UUID, outputUID: String?) -> [String: Any] {
        var aggregate: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Notchako Visualizer",
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceTapListKey: [[
                kAudioSubTapDriftCompensationKey: true,
                kAudioSubTapUIDKey: tapUUID.uuidString,
            ]],
        ]
        if let outputUID {
            aggregate[kAudioAggregateDeviceMainSubDeviceKey] = outputUID
            aggregate[kAudioAggregateDeviceSubDeviceListKey] = [[kAudioSubDeviceUIDKey: outputUID]]
        }
        return aggregate
    }

    /// A tap on everything the Mac plays, which leaves the sound itself untouched.
    static func tapDescription() -> CATapDescription {
        let description = CATapDescription(stereoGlobalTapButExcludeProcesses: [])
        description.uuid = UUID()
        description.isPrivate = true
        description.muteBehavior = .unmuted
        return description
    }

    // MARK: Core Audio

    private func startTap() {
        let description = Self.tapDescription()
        do {
            tapID = try hardware.createProcessTap(description)
        } catch {
            fail(error)
            return
        }
        if let rate = hardware.sampleRate(ofTap: tapID), rate > 0 {
            sampleRate = Float(rate)
        }
        let aggregate = Self.aggregateDescription(tapUUID: description.uuid, outputUID: hardware.defaultOutputDeviceUID())
        do {
            aggregateID = try hardware.createAggregateDevice(aggregate)
        } catch {
            releaseTap()
            fail(error)
            return
        }
        do {
            io = try hardware.startIO(on: aggregateID, queue: queue) { [weak self] list in
                self?.process(list)
            }
        } catch {
            releaseTap()
            fail(error)
            return
        }
        running = true
        lastAudible = -.infinity
        analyzer.reset()
        setState(.running)
    }

    /// Releases whatever exists, in reverse order of creation.
    private func releaseTap() {
        if let io { hardware.stopIO(io) }
        io = nil
        if aggregateID != kAudioObjectUnknown { hardware.destroyAggregateDevice(aggregateID) }
        if tapID != kAudioObjectUnknown { hardware.destroyProcessTap(tapID) }
        aggregateID = AudioObjectID(kAudioObjectUnknown)
        tapID = AudioObjectID(kAudioObjectUnknown)
        running = false
        analyzer.reset()
        shared.withLock { $0.mailbox = nil }
    }

    private func fail(_ error: Error) {
        let hardwareError = error as? AudioHardwareError
        log.error("Audio capture did not start: \(hardwareError?.reason ?? "unknown error", privacy: .public)")
        if hardwareError?.isPermissionDenied == true {
            setState(.permissionDenied)
        } else {
            setState(.failed(reason: hardwareError?.reason ?? "\(error)"))
        }
    }

    // MARK: Analysis

    private func process(_ list: UnsafePointer<AudioBufferList>) {
        guard running else { return }
        analyzer.consume(list, sampleRate: sampleRate) { levels, audible in
            let time = now()
            if audible { lastAudible = time }
            offer(AudioLevels(levels: levels, signal: time - lastAudible < Self.signalHold), at: time)
        }
    }

    private func offer(_ levels: AudioLevels, at time: TimeInterval) {
        switch throttle.offer(levels, at: time) {
        case .deliver(let levels):
            post(levels)
        case .flush(let delay):
            let scheduled = generation
            queue.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self, self.running, self.generation == scheduled else { return }
                if let levels = self.throttle.flush(at: self.now()) { self.post(levels) }
            }
        case .none:
            break
        }
    }

    /// Hands levels to the callback queue. Only one delivery is ever queued; it
    /// picks up whatever is newest when it runs.
    private func post(_ levels: AudioLevels) {
        let schedule = shared.withLock { shared -> Bool in
            shared.mailbox = levels
            guard !shared.deliveryScheduled else { return false }
            shared.deliveryScheduled = true
            return true
        }
        guard schedule else { return }
        callbackQueue.async { [weak self] in
            guard let self else { return }
            let levels = self.shared.withLock { shared -> AudioLevels? in
                shared.deliveryScheduled = false
                defer { shared.mailbox = nil }
                return shared.mailbox
            }
            if let levels { self.onLevels?(levels) }
        }
    }

    private func setState(_ state: State) {
        let changed = shared.withLock { shared -> Bool in
            guard shared.state != state else { return false }
            shared.state = state
            return true
        }
        guard changed else { return }
        callbackQueue.async { [weak self] in self?.onStateChange?(state) }
    }

    private func onQueue(_ work: () -> Void) {
        if DispatchQueue.getSpecific(key: queueKey) == true { work() } else { queue.sync(execute: work) }
    }
}
