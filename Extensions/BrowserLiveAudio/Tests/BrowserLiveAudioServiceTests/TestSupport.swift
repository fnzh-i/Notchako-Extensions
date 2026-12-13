import BrowserLiveAudioContract
import BrowserLiveAudioEngine
@testable import BrowserLiveAudioService
import Darwin
import Foundation
import NotchakoExtensionKit
import NotchakoExtensionRuntime
import XCTest

// MARK: - Engine stand-ins

/// Records what the service asks of the audio tap. Never touches Core Audio.
final class FakeLevelMonitor: LevelMonitoring, @unchecked Sendable {
    var onLevels: (@Sendable (AudioLevels) -> Void)?
    var onStateChange: (@Sendable (AudioLevelMonitor.State) -> Void)?
    private(set) var state = AudioLevelMonitor.State.stopped
    private(set) var starts: [(bandCount: Int, rate: Int)] = []
    private(set) var stops = 0
    /// What the next start ends in, as the real tap would report it.
    var startOutcome = AudioLevelMonitor.State.running

    var isRunning: Bool { state == .running }
    var lastStart: (bandCount: Int, rate: Int)? { starts.last }

    func start(bandCount: Int, maximumRate: Int) {
        starts.append((bandCount, maximumRate))
        set(startOutcome)
    }

    func stop() {
        stops += 1
        set(.stopped)
    }

    /// Delivers a reading as the tap's callback would.
    func emit(_ levels: [Float], signal: Bool = true) {
        onLevels?(AudioLevels(levels: levels, signal: signal))
    }

    func set(_ newState: AudioLevelMonitor.State) {
        guard newState != state else { return }
        state = newState
        onStateChange?(newState)
    }
}

/// Records what the service asks of the now-playing adapter. Never runs perl.
final class FakeNowPlayingMonitor: NowPlayingMonitoring, @unchecked Sendable {
    private(set) var starts = 0
    private(set) var stops = 0
    private(set) var commands: [PlaybackCommand] = []
    private var update: (@Sendable (NowPlayingUpdate) -> Void)?
    private var problem: (@Sendable (NowPlayingProblem) -> Void)?

    var isAvailable: Bool { true }
    var isRunning: Bool { update != nil }

    func start(_ update: @escaping @Sendable (NowPlayingUpdate) -> Void,
               problem: @escaping @Sendable (NowPlayingProblem) -> Void) {
        starts += 1
        self.update = update
        self.problem = problem
    }

    func stop() {
        stops += 1
        update = nil
        problem = nil
    }

    /// Reports a problem as the real monitor would after a refused start.
    func fail(_ value: NowPlayingProblem) { problem?(value) }

    func send(_ command: PlaybackCommand) { commands.append(command) }

    func deliver(_ value: NowPlayingUpdate) { update?(value) }
}

final class FakePower: PowerConditions {
    var onChange: (@MainActor () -> Void)?
    private(set) var isLowPowerModeEnabled = false
    private(set) var thermalState = ProcessInfo.ThermalState.nominal

    @MainActor
    func set(lowPower: Bool? = nil, thermal: ProcessInfo.ThermalState? = nil) {
        if let lowPower { isLowPowerModeEnabled = lowPower }
        if let thermal { thermalState = thermal }
        onChange?()
    }
}

/// Time moves only when a test calls `advance`. Due work runs in deadline order.
@MainActor
final class ManualServiceClock: ServiceClock {
    final class Work: ScheduledWork {
        let deadline: TimeInterval
        let order: Int
        let action: @MainActor () -> Void
        var cancelled = false
        init(deadline: TimeInterval, order: Int, action: @escaping @MainActor () -> Void) {
            self.deadline = deadline
            self.order = order
            self.action = action
        }
        func cancel() { cancelled = true }
    }

    private(set) var now: TimeInterval = 1_000
    private var pending: [Work] = []
    private var counter = 0

    var scheduledCount: Int { pending.filter { !$0.cancelled }.count }

    func schedule(after seconds: TimeInterval, _ work: @escaping @MainActor () -> Void) -> ScheduledWork {
        counter += 1
        let item = Work(deadline: now + max(0, seconds), order: counter, action: work)
        pending.append(item)
        return item
    }

    func advance(by seconds: TimeInterval) {
        let target = now + seconds
        while let next = pending.filter({ !$0.cancelled && $0.deadline <= target })
            .min(by: { ($0.deadline, $0.order) < ($1.deadline, $1.order) }) {
            pending.removeAll { $0 === next }
            now = max(now, next.deadline)
            next.action()
        }
        pending.removeAll { $0.cancelled }
        now = target
    }
}

@MainActor
final class RecordingDelegate: LiveAudioServiceDelegate {
    private(set) var windows: [LiveAudioService.WindowFocus] = []
    private(set) var indicator: [Bool] = []
    private(set) var quitRequests = 0
    private(set) var problems: [LiveAudioService.ListenProblem] = []

    func liveAudioService(_ service: LiveAudioService, showWindow focus: LiveAudioService.WindowFocus) {
        windows.append(focus)
    }
    func liveAudioService(_ service: LiveAudioService, showCaptureIndicator visible: Bool) {
        indicator.append(visible)
    }
    func liveAudioServiceShouldQuit(_ service: LiveAudioService) { quitRequests += 1 }
    func liveAudioService(_ service: LiveAudioService, couldNotListen problem: LiveAudioService.ListenProblem) {
        problems.append(problem)
    }
}

// MARK: - Code identities

let testTeam = "ABCDE12345"

let directHost = "dev.fnsh.notchako.direct"
let appStoreHost = LiveAudioService.appStoreHostIdentifier

/// Answers as if Notchako and the companion were both signed by `testTeam`.
/// A peer allowed to be `hostIdentifier` is signed as that edition.
struct TrustingInspector: ExtensionCodeInspecting {
    var hostIdentifier = directHost

    func identity(ofPeer peer: ExtensionPeerCredentials, pin: ExtensionCodePin?) throws -> ExtensionCodeIdentity {
        let identifier = pin.flatMap { $0.identifiers.contains(hostIdentifier) ? hostIdentifier : $0.identifiers.sorted().first }
        return ExtensionCodeIdentity(bundleIdentifier: identifier, teamIdentifier: pin?.team,
                                     signature: .certificate, satisfiesPinnedRequirement: pin != nil, userID: peer.userID)
    }
    func identity(ofBundleAt url: URL, pin: ExtensionCodePin?) throws -> ExtensionCodeIdentity {
        ExtensionCodeIdentity(bundleIdentifier: pin?.identifiers.sorted().first, teamIdentifier: pin?.team,
                              signature: .certificate, satisfiesPinnedRequirement: pin != nil)
    }
    func identityOfCurrentProcess() throws -> ExtensionCodeIdentity {
        ExtensionCodeIdentity(bundleIdentifier: "dev.fnsh.test", teamIdentifier: testTeam, signature: .certificate,
                              satisfiesPinnedRequirement: false, userID: geteuid())
    }
}

let trustingValidator = ExtensionSecurityValidator(policy: .release, inspector: TrustingInspector())

// MARK: - Files

/// The package's own manifest.json, so the tests use what ships.
func packageManifest() throws -> ExtensionManifest {
    let url = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("manifest.json")
    return try ExtensionManifest.decode(Data(contentsOf: url))
}

/// A fresh private folder with a short path, so the socket path fits `sun_path`.
func shortTemporaryDirectory() throws -> URL {
    let base = FileManager.default.temporaryDirectory.appendingPathComponent("la.XXXXXX").path
    var template = Array(base.utf8CString)
    guard let made = mkdtemp(&template) else { throw ExtensionSocketError.system(call: "mkdtemp", code: errno) }
    return URL(fileURLWithPath: String(cString: made), isDirectory: true)
}

// MARK: - Waiting

/// Polls `condition` with short real sleeps, letting queued main-actor work run.
@MainActor
@discardableResult
func eventually(timeout: TimeInterval = 5, _ condition: () -> Bool) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if condition() { return true }
        try? await Task.sleep(nanoseconds: 3_000_000)
    }
    return condition()
}

/// Fails the test when `condition` does not hold within `timeout`.
@MainActor
func expect(timeout: TimeInterval = 5, file: StaticString = #filePath, line: UInt = #line,
            _ condition: () -> Bool) async {
    let held = await eventually(timeout: timeout, condition)
    XCTAssertTrue(held, "condition did not hold in time", file: file, line: line)
}

/// Lets already queued work run, for checks that something did not happen.
@MainActor
func settle(_ seconds: TimeInterval = 0.15) async {
    try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
}

// MARK: - A host that speaks frames by hand

/// Plays Notchako over an in-memory transport and records every frame the
/// companion writes, including topics a real host would ignore.
final class RawHost: @unchecked Sendable {
    let transport: ExtensionInMemoryTransport
    let welcome: ExtensionWelcome
    private let lock = NSLock()
    private var buffer: Data
    private var received: [ExtensionFrame] = []
    private var closedByPeer = false
    private var sequence: UInt64 = 1
    private var reader: Task<Void, Never>?

    private init(transport: ExtensionInMemoryTransport, welcome: ExtensionWelcome, buffer: Data) {
        self.transport = transport
        self.welcome = welcome
        self.buffer = buffer
    }

    /// Connects to `server` and completes the handshake. With `reading`
    /// false nothing more is read until `startReading()`.
    static func connect(to server: ExtensionCompanionServer, capacity: Int = 64 * 1024,
                        reading: Bool = true, hostIdentifier: String = directHost) async throws -> RawHost {
        let (host, companion) = ExtensionInMemoryTransport.pair(capacity: capacity)
        server.accept(companion)
        let hello = ExtensionHello(hostBundleIdentifier: hostIdentifier, hostVersion: ExtensionVersion(2, 0, 0),
                                   apiVersions: 1...1)
        try await host.send(ExtensionFrameCodec.encode(ExtensionFrame(
            kind: .hello, session: ExtensionFrame.noSession, sequence: 1, topic: ExtensionHello.topic,
            payload: try ExtensionJSON.encode(hello))))
        var buffer = Data()
        while true {
            if let frame = try ExtensionFrameCodec.decode(from: &buffer) {
                guard frame.kind == .welcome else { throw ExtensionError.protocolViolation("Expected a welcome.") }
                let welcome = try ExtensionJSON.decode(ExtensionWelcome.self, from: frame.payload)
                let raw = RawHost(transport: host, welcome: welcome, buffer: buffer)
                if reading { raw.startReading() }
                return raw
            }
            let chunk = try await host.receive(upTo: 64 * 1024)
            guard !chunk.isEmpty else { throw ExtensionError.disconnected }
            buffer.append(chunk)
        }
    }

    func startReading() {
        guard reader == nil else { return }
        reader = Task.detached { [self] in
            while true {
                while let frame = lock.withLock({ try? ExtensionFrameCodec.decode(from: &buffer) }) {
                    lock.withLock { received.append(frame) }
                }
                guard let chunk = try? await transport.receive(upTo: 64 * 1024), !chunk.isEmpty else {
                    lock.withLock { closedByPeer = true }
                    return
                }
                lock.withLock { buffer.append(chunk) }
            }
        }
    }

    var frames: [ExtensionFrame] { lock.withLock { received } }
    var isClosed: Bool { lock.withLock { closedByPeer } }

    func events(_ topic: String) -> [ExtensionFrame] { frames.filter { $0.kind == .event && $0.topic == topic } }

    func decoded<P: ExtensionPayload>(_ type: P.Type) -> [P] {
        events(P.topic).compactMap { try? ExtensionJSON.decode(P.self, from: $0.payload) }
    }

    var statuses: [ExtensionStatusReport] { decoded(ExtensionStatusReport.self) }
    var levels: [AudioLevelsEvent] { decoded(AudioLevelsEvent.self) }

    var goodbye: ExtensionGoodbye.Reason? {
        frames.last { $0.kind == .goodbye }.flatMap { try? ExtensionJSON.decode(ExtensionGoodbye.self, from: $0.payload) }?.reason
    }

    func send<P: ExtensionPayload>(_ payload: P) async throws {
        try await send(topic: P.topic, payload: ExtensionJSON.encode(payload))
    }

    /// Sends any body on any topic, valid or not.
    func send(topic: String, payload: Data) async throws {
        try await write(.command, topic: topic, payload: payload)
    }

    func sayGoodbye(_ reason: ExtensionGoodbye.Reason) async throws {
        try await write(.goodbye, topic: ExtensionGoodbye.topic, payload: ExtensionJSON.encode(ExtensionGoodbye(reason: reason)))
    }

    /// Drops the connection without a goodbye, like a crash.
    func drop() { transport.close() }

    private func write(_ kind: ExtensionFrame.Kind, topic: String, payload: Data) async throws {
        let next = lock.withLock { () -> UInt64 in
            sequence += 1
            return sequence
        }
        try await transport.send(ExtensionFrameCodec.encode(ExtensionFrame(
            kind: kind, session: welcome.session, sequence: next, topic: topic, payload: payload)))
    }
}

// MARK: - Harness

/// One service with fake parts, listening in a private temporary folder.
@MainActor
final class Harness {
    let levels = FakeLevelMonitor()
    let nowPlaying = FakeNowPlayingMonitor()
    let power = FakePower()
    let preferences: InMemoryPreferenceStore
    let clock = ManualServiceClock()
    let delegate = RecordingDelegate()
    let directory: URL
    let service: LiveAudioService
    /// The edition the connecting host announces and is signed as.
    let hostIdentifier: String

    init(consent: Bool = true, synthetic: Bool = false, storedPermission: Bool? = nil, directory: URL? = nil,
         socketDirectory: (() throws -> URL)? = nil, hostIdentifier: String = directHost) throws {
        let folder = try directory ?? shortTemporaryDirectory()
        self.directory = folder
        self.hostIdentifier = hostIdentifier
        preferences = InMemoryPreferenceStore(consent ? [CompanionSettings.Key.captureConsent: true] : [:])
        preferences.set(storedPermission, forKey: CompanionSettings.Key.systemPermission)
        var configuration = LiveAudioServiceConfiguration(
            loadManifest: { try packageManifest() },
            socketDirectory: socketDirectory ?? { folder },
            validator: ExtensionSecurityValidator(policy: .release,
                                                  inspector: TrustingInspector(hostIdentifier: hostIdentifier)))
        #if DEBUG
        configuration.isSynthetic = synthetic
        #endif
        service = LiveAudioService(configuration: configuration, dependencies: LiveAudioServiceDependencies(
            levelMonitor: levels, nowPlayingMonitor: nowPlaying, power: power, preferences: preferences, clock: clock))
        service.delegate = delegate
    }

    var server: ExtensionCompanionServer { service.companionServer! }

    /// Starts listening and connects a raw host.
    func connect(capacity: Int = 64 * 1024, reading: Bool = true) async throws -> RawHost {
        if service.companionServer == nil { service.start() }
        let host = try await RawHost.connect(to: server, capacity: capacity, reading: reading,
                                             hostIdentifier: hostIdentifier)
        _ = await eventually { self.service.isHostConnected }
        return host
    }

    func finish() async {
        await service.prepareToQuit()
        try? FileManager.default.removeItem(at: directory)
    }
}
