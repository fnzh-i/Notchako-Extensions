import CoreAudio
import Foundation
import os
@testable import BrowserLiveAudioEngine

/// Collects values delivered on another queue.
final class Collector<Value>: @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock()
    private var storage: [Value] = []

    func append(_ value: Value) { lock.withLock { storage.append(value) } }
    var values: [Value] { lock.withLock { storage } }
}

/// Waits up to `timeout` seconds for `condition`.
func eventually(timeout: TimeInterval = 3, _ condition: () -> Bool) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if condition() { return true }
        try? await Task.sleep(nanoseconds: 10_000_000)
    }
    return condition()
}

/// Lets queued callbacks run, for checks that something did not happen.
func settle(_ seconds: TimeInterval = 0.2) async {
    try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
}

/// A sine wave, mono.
func sine(_ frequency: Float, amplitude: Float = 0.8, count: Int, sampleRate: Float = 48_000, offset: Int = 0) -> [Float] {
    (0..<count).map { amplitude * sin(2 * .pi * frequency * Float($0 + offset) / sampleRate) }
}

/// Repeatable noise in -amplitude…amplitude.
func noise(count: Int, amplitude: Float = 0.3, seed: UInt64 = 1) -> [Float] {
    var state = seed
    return (0..<count).map { _ in
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return amplitude * (Float(state >> 40) / Float(1 << 24) * 2 - 1)
    }
}

/// Copies a mono signal into both channels of an interleaved stereo buffer.
func stereo(_ mono: [Float]) -> [Float] { mono.flatMap { [$0, $0] } }

/// A stand-in for Core Audio that records every call and can fail on purpose.
final class FakeAudioHardware: AudioHardwareAccess, @unchecked Sendable {
    enum Call: Equatable {
        case createTap, sampleRate, defaultOutput, createAggregate, startIO, stopIO, destroyAggregate, destroyTap
    }

    private let lock = OSAllocatedUnfairLock()
    private var _calls: [Call] = []
    private var _taps: [CATapDescription] = []
    private var _aggregates: [[String: Any]] = []
    private var handler: ((UnsafePointer<AudioBufferList>) -> Void)?
    private var queue: DispatchQueue?

    var failTap: OSStatus?
    var failAggregate: OSStatus?
    var failIO: OSStatus?
    var reportedSampleRate: Double? = 48_000

    var calls: [Call] { lock.withLock { _calls } }
    var taps: [CATapDescription] { lock.withLock { _taps } }
    var aggregates: [[String: Any]] { lock.withLock { _aggregates } }

    /// Objects created and not yet destroyed: taps, aggregate devices, IO procs.
    var live: (taps: Int, aggregates: Int, io: Int) {
        let calls = self.calls
        func count(_ call: Call) -> Int { calls.filter { $0 == call }.count }
        return (count(.createTap) - count(.destroyTap), count(.createAggregate) - count(.destroyAggregate),
                count(.startIO) - count(.stopIO))
    }

    private func record(_ call: Call) { lock.withLock { _calls.append(call) } }

    func createProcessTap(_ description: CATapDescription) throws -> AudioObjectID {
        if let failTap { throw AudioHardwareError(.createTap, status: failTap) }
        record(.createTap)
        lock.withLock { _taps.append(description) }
        return 11
    }

    func sampleRate(ofTap tap: AudioObjectID) -> Double? {
        record(.sampleRate)
        return reportedSampleRate
    }

    func defaultOutputDeviceUID() -> String? {
        record(.defaultOutput)
        return "fake-output"
    }

    func createAggregateDevice(_ description: [String: Any]) throws -> AudioObjectID {
        if let failAggregate { throw AudioHardwareError(.createAggregateDevice, status: failAggregate) }
        record(.createAggregate)
        lock.withLock { _aggregates.append(description) }
        return 22
    }

    func startIO(on device: AudioObjectID, queue: DispatchQueue,
                 handler: @escaping (UnsafePointer<AudioBufferList>) -> Void) throws -> AudioIOHandle {
        if let failIO { throw AudioHardwareError(.startDevice, status: failIO) }
        record(.startIO)
        lock.withLock {
            self.handler = handler
            self.queue = queue
        }
        return AudioIOHandle(device: device)
    }

    func stopIO(_ handle: AudioIOHandle) {
        record(.stopIO)
        lock.withLock { handler = nil }
    }

    func destroyAggregateDevice(_ device: AudioObjectID) { record(.destroyAggregate) }
    func destroyProcessTap(_ tap: AudioObjectID) { record(.destroyTap) }

    /// Delivers interleaved samples on the IO queue, as Core Audio would.
    /// Returns false when no IO proc is running.
    @discardableResult
    func push(_ interleaved: [Float], channels: Int = 2) -> Bool {
        guard let queue = lock.withLock({ self.queue }) else { return false }
        return queue.sync {
            guard let handler = lock.withLock({ self.handler }) else { return false }
            var samples = interleaved
            samples.withUnsafeMutableBufferPointer { pointer in
                var list = AudioBufferList(
                    mNumberBuffers: 1,
                    mBuffers: AudioBuffer(mNumberChannels: UInt32(channels),
                                          mDataByteSize: UInt32(pointer.count * MemoryLayout<Float>.size),
                                          mData: pointer.baseAddress))
                withUnsafePointer(to: &list) { handler($0) }
            }
            return true
        }
    }
}

/// A stand-in for the adapter process. Nothing is ever spawned.
final class FakeAdapterProcess: AdapterProcess, @unchecked Sendable {
    let launch: AdapterLaunch
    private let lock = OSAllocatedUnfairLock()
    private var _ran = false
    private var _terminated = false
    private var _waited = false
    var failToRun = false

    init(_ launch: AdapterLaunch) { self.launch = launch }

    var ran: Bool { lock.withLock { _ran } }
    var terminated: Bool { lock.withLock { _terminated } }
    var waited: Bool { lock.withLock { _waited } }

    func run() throws {
        if failToRun { throw CocoaError(.executableLoad) }
        lock.withLock { _ran = true }
    }

    /// Like `Process`, terminating reports the end.
    func terminate() {
        let first = lock.withLock { () -> Bool in
            defer { _terminated = true }
            return !_terminated
        }
        if first { launch.termination?() }
    }

    func waitUntilExit() { lock.withLock { _waited = true } }

    /// Writes to the fake's standard output.
    func emit(_ text: String) { launch.output?(Data(text.utf8)) }

    /// The process ends by itself.
    func crash() { terminate() }
}

/// Makes fakes and remembers them.
final class FakeAdapterFactory: @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock()
    private var _processes: [FakeAdapterProcess] = []

    var processes: [FakeAdapterProcess] { lock.withLock { _processes } }
    var streams: [FakeAdapterProcess] { processes.filter { $0.launch.arguments.contains("stream") } }

    var factory: AdapterProcessFactory {
        { [self] launch in
            let process = FakeAdapterProcess(launch)
            lock.withLock { _processes.append(process) }
            return process
        }
    }
}

/// A fixed answer for the app's signature check, counting how often it was asked.
final class FakeIntegrity: AdapterIntegrityChecking, @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock()
    private var _checks = 0
    let answer: AdapterIntegrity

    init(_ answer: AdapterIntegrity = .valid) { self.answer = answer }

    var checks: Int { lock.withLock { _checks } }

    func check() -> AdapterIntegrity {
        lock.withLock { _checks += 1 }
        return answer
    }
}

let fakeResources = AdapterResources(
    script: FileManager.default.temporaryDirectory.appendingPathComponent("Example.app/Contents/Resources/mediaremote-adapter.pl"),
    framework: FileManager.default.temporaryDirectory.appendingPathComponent("Example.app/Contents/Frameworks/MediaRemoteAdapter.framework"))
