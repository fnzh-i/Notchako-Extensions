#if DEBUG
import CoreAudio
import Foundation
import os

/// Debug builds only: a stand-in for Core Audio that plays a made-up song (a
/// kick drum, a chord and a hi-hat) into the real analysis path. End-to-end
/// checks use it to see moving bars without any audio permission.
///
/// It can also be driven by hand with `push(_:channels:)`, and it counts the
/// objects it hands out so a check can see that `stop` released them all.
public final class SyntheticAudioHardware: AudioHardwareAccess, @unchecked Sendable {
    public struct Counts: Equatable, Sendable {
        public var taps = 0
        public var aggregateDevices = 0
        public var ioProcs = 0
    }

    public let sampleRate: Double
    /// Frames per generated buffer.
    public let framesPerBuffer: Int

    /// Objects created and not yet destroyed.
    public var live: Counts { state.withLock { $0.live } }

    private struct State {
        var live = Counts()
        var nextID: AudioObjectID = 100
        var handler: ((UnsafePointer<AudioBufferList>) -> Void)?
        var queue: DispatchQueue?
        var timer: DispatchSourceTimer?
        var frame = 0
    }

    private let automatic: Bool
    private let state = OSAllocatedUnfairLock(initialState: State())

    /// - Parameter automatic: generate sound on a timer while started; when
    ///   false, nothing plays until `push` is called.
    public init(automatic: Bool = true, sampleRate: Double = 48_000, framesPerBuffer: Int = 512) {
        self.automatic = automatic
        self.sampleRate = sampleRate
        self.framesPerBuffer = framesPerBuffer
    }

    public func createProcessTap(_ description: CATapDescription) throws -> AudioObjectID {
        state.withLock { s in
            s.live.taps += 1
            s.nextID += 1
            return s.nextID
        }
    }

    public func sampleRate(ofTap tap: AudioObjectID) -> Double? { sampleRate }

    public func defaultOutputDeviceUID() -> String? { "synthetic-output" }

    public func createAggregateDevice(_ description: [String: Any]) throws -> AudioObjectID {
        state.withLock { s in
            s.live.aggregateDevices += 1
            s.nextID += 1
            return s.nextID
        }
    }

    public func startIO(on device: AudioObjectID, queue: DispatchQueue,
                        handler: @escaping (UnsafePointer<AudioBufferList>) -> Void) throws -> AudioIOHandle {
        let timer: DispatchSourceTimer? = automatic ? DispatchSource.makeTimerSource(queue: queue) : nil
        if let timer {
            let period = Double(framesPerBuffer) / sampleRate
            timer.schedule(deadline: .now() + period, repeating: period)
            timer.setEventHandler { [weak self] in self?.generate() }
        }
        state.withLock { s in
            s.live.ioProcs += 1
            s.handler = handler
            s.queue = queue
            s.timer = timer
        }
        timer?.resume()
        return AudioIOHandle(device: device)
    }

    public func stopIO(_ handle: AudioIOHandle) {
        let timer = state.withLock { s -> DispatchSourceTimer? in
            s.live.ioProcs -= 1
            s.handler = nil
            s.queue = nil
            defer { s.timer = nil }
            return s.timer
        }
        timer?.cancel()
    }

    public func destroyAggregateDevice(_ device: AudioObjectID) {
        state.withLock { $0.live.aggregateDevices -= 1 }
    }

    public func destroyProcessTap(_ tap: AudioObjectID) {
        state.withLock { $0.live.taps -= 1 }
    }

    /// Delivers interleaved samples through the IO proc, on its queue, as the
    /// real tap would. Does nothing while stopped.
    public func push(_ interleaved: [Float], channels: Int = 2) {
        guard let queue = state.withLock({ $0.queue }) else { return }
        queue.sync { deliver(interleaved, channels: channels) }
    }

    private func deliver(_ interleaved: [Float], channels: Int) {
        guard let handler = state.withLock({ $0.handler }) else { return }
        var samples = interleaved
        samples.withUnsafeMutableBufferPointer { pointer in
            var list = AudioBufferList(
                mNumberBuffers: 1,
                mBuffers: AudioBuffer(mNumberChannels: UInt32(channels),
                                      mDataByteSize: UInt32(pointer.count * MemoryLayout<Float>.size),
                                      mData: pointer.baseAddress))
            withUnsafePointer(to: &list) { handler($0) }
        }
    }

    /// The made-up song: a kick twice a second, an A minor chord, a hi-hat.
    private func generate() {
        let start = state.withLock { s -> Int in
            defer { s.frame += framesPerBuffer }
            return s.frame
        }
        var samples = [Float](repeating: 0, count: framesPerBuffer * 2)
        for i in 0..<framesPerBuffer {
            let t = Double(start + i) / sampleRate
            let beat = t.truncatingRemainder(dividingBy: 0.5)
            let kick = sin(2 * .pi * 55 * t) * exp(-beat * 18)
            let chord = (sin(2 * .pi * 220 * t) + sin(2 * .pi * 261.6 * t) + sin(2 * .pi * 329.6 * t)) / 3
            let hatPhase = (t + 0.25).truncatingRemainder(dividingBy: 0.25)
            let hat = sin(2 * .pi * 6_000 * t) * exp(-hatPhase * 60)
            let value = Float(0.5 * kick + 0.2 * chord + 0.15 * hat)
            samples[i * 2] = value
            samples[i * 2 + 1] = value
        }
        deliver(samples, channels: 2)
    }
}
#endif
