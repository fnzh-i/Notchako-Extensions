import Accelerate
import CoreAudio
import Foundation

/// Turns a stream of audio samples into band levels (0…1).
///
/// Samples go into a 1024-sample window that slides by 512 (50% overlap). Each
/// full window is Hann-weighted, run through a real FFT and summed into bands.
/// Nothing is kept beyond that one window: samples are overwritten as new ones
/// arrive and the window is cleared on `reset()`.
///
/// Not thread-safe: use it from one queue.
public final class BandAnalyzer {
    public static let fftSize = 1024
    public static let hop = 512
    /// Below this total FFT energy a window counts as silence.
    public static let silenceThreshold: Float = 1e-6

    public let bandCount: Int
    public let edges: [Float]

    private let n = BandAnalyzer.fftSize
    private let hop = BandAnalyzer.hop
    private let log2n = vDSP_Length(10)
    private let setup: FFTSetup
    private let window: [Float]
    private var ring: [Float]
    private var ringCount = 0
    private var windowed: [Float]
    private var real: [Float]
    private var imag: [Float]
    private var magnitudes: [Float]
    private var peaks: [Float]
    private var smoothed: [Float]

    public init(bandCount: Int = 4) {
        edges = BandLayout.edges(bandCount: bandCount)
        self.bandCount = edges.count - 1
        setup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2))!
        var w = [Float](repeating: 0, count: n)
        vDSP_hann_window(&w, vDSP_Length(n), Int32(vDSP_HANN_NORM))
        window = w
        ring = [Float](repeating: 0, count: n)
        windowed = [Float](repeating: 0, count: n)
        real = [Float](repeating: 0, count: n / 2)
        imag = [Float](repeating: 0, count: n / 2)
        magnitudes = [Float](repeating: 0, count: n / 2)
        peaks = [Float](repeating: 1e-4, count: self.bandCount)
        smoothed = [Float](repeating: 0, count: self.bandCount)
    }

    deinit { vDSP_destroy_fftsetup(setup) }

    /// Forgets the window and the loudness history.
    public func reset() {
        ringCount = 0
        for i in ring.indices { ring[i] = 0 }
        for i in peaks.indices { peaks[i] = 1e-4 }
        for i in smoothed.indices { smoothed[i] = 0 }
    }

    /// Feeds interleaved samples; only the first channel is analysed. `emit`
    /// runs once per full window with the levels and whether it was audible.
    public func consume(_ samples: UnsafePointer<Float>, frames: Int, channels: Int, sampleRate: Float,
                        emit: (_ levels: [Float], _ audible: Bool) -> Void) {
        let channels = max(channels, 1)
        for frame in 0..<max(frames, 0) {
            ring[ringCount] = samples[frame * channels]
            ringCount += 1
            if ringCount == n {
                let levels = analyse(sampleRate: sampleRate)
                emit(levels, magnitudes.reduce(0, +) > Self.silenceThreshold)
                // Keep the second half (50% overlap).
                ring.withUnsafeMutableBufferPointer { r in
                    for i in 0..<(n - hop) { r[i] = r[i + hop] }
                }
                ringCount = n - hop
            }
        }
    }

    /// Reads the first buffer of a Core Audio buffer list (32-bit float samples).
    public func consume(_ list: UnsafePointer<AudioBufferList>, sampleRate: Float,
                        emit: (_ levels: [Float], _ audible: Bool) -> Void) {
        let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: list))
        guard let buffer = buffers.first, let data = buffer.mData else { return }
        let channels = max(Int(buffer.mNumberChannels), 1)
        let frames = Int(buffer.mDataByteSize) / (MemoryLayout<Float>.size * channels)
        consume(data.assumingMemoryBound(to: Float.self), frames: frames, channels: channels,
                sampleRate: sampleRate, emit: emit)
    }

    private func analyse(sampleRate: Float) -> [Float] {
        vDSP_vmul(ring, 1, window, 1, &windowed, 1, vDSP_Length(n))
        let n = self.n
        let log2n = self.log2n
        let setup = self.setup
        real.withUnsafeMutableBufferPointer { rp in
            imag.withUnsafeMutableBufferPointer { ip in
                var split = DSPSplitComplex(realp: rp.baseAddress!, imagp: ip.baseAddress!)
                windowed.withUnsafeBufferPointer { wp in
                    wp.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: n / 2) {
                        vDSP_ctoz($0, 2, &split, 1, vDSP_Length(n / 2))
                    }
                }
                vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(FFT_FORWARD))
                vDSP_zvmags(&split, 1, &magnitudes, 1, vDSP_Length(n / 2))
            }
        }
        return Self.bandLevels(magnitudes: magnitudes, sampleRate: sampleRate, fftSize: n, edges: edges,
                               peaks: &peaks, smoothed: &smoothed)
    }

    /// Turns FFT magnitudes into 0…1 band levels. Each band is compared to its
    /// own recent peak, so the bars react to beats at any volume. Pure function.
    public static func bandLevels(magnitudes: [Float], sampleRate: Float, fftSize: Int, edges: [Float],
                                  peaks: inout [Float], smoothed: inout [Float]) -> [Float] {
        let bandCount = edges.count - 1
        let binHz = sampleRate / Float(fftSize)
        var out = [Float](repeating: 0, count: bandCount)
        for band in 0..<bandCount {
            let lo = max(1, Int(edges[band] / binHz))
            let hi = min(magnitudes.count - 1, max(lo, Int(edges[band + 1] / binHz)))
            var sum: Float = 0
            for i in lo...hi { sum += magnitudes[i] }
            let energy = sqrt(sum / Float(hi - lo + 1))
            peaks[band] = max(energy, peaks[band] * 0.995, 1e-4)
            var level = energy / peaks[band]
            level = pow(level, 1.6)                       // make beats pop
            // Fast attack, slower release: snappy but not jittery.
            let k: Float = level > smoothed[band] ? 0.65 : 0.18
            smoothed[band] += (level - smoothed[band]) * k
            out[band] = min(max(smoothed[band], 0), 1)
        }
        return out
    }

    /// The classic four bands.
    public static func bandLevels(magnitudes: [Float], sampleRate: Float, fftSize: Int,
                                  peaks: inout [Float], smoothed: inout [Float]) -> [Float] {
        bandLevels(magnitudes: magnitudes, sampleRate: sampleRate, fftSize: fftSize, edges: BandLayout.fourBandEdges,
                   peaks: &peaks, smoothed: &smoothed)
    }
}
