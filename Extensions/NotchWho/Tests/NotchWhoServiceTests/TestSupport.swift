import Darwin
import Foundation
import NotchakoExtensionKit
import NotchakoExtensionRuntime
import NotchWhoContract
import NotchWhoEngine
import Observation
@testable import NotchWhoService

// MARK: - Fixtures

let testTeam = "ABCDE12345"
let testHost = ExtensionHostIdentity(bundleIdentifier: "dev.fnsh.notchako.direct", version: ExtensionVersion(2, 0, 0))

/// The package folder, found from this file so tests read the real manifest and Info.plist.
let packageDirectory = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

func packageManifest() throws -> ExtensionManifest {
    try ExtensionManifest.decode(Data(contentsOf: packageDirectory.appendingPathComponent("manifest.json")))
}

/// Topics a host accepts from NotchWho.
let notchWhoEventTopics = ExtensionKitTopics.events.union([NotchWhoPhaseEvent.topic, NotchWhoStatusEvent.topic])

// MARK: - Code identities

/// Answers with fixed identities instead of asking Security.framework.
struct FakeInspector: ExtensionCodeInspecting {
    func identity(ofPeer peer: ExtensionPeerCredentials, pin: ExtensionCodePin?) throws -> ExtensionCodeIdentity {
        ExtensionCodeIdentity(bundleIdentifier: pin?.identifiers.sorted().first, teamIdentifier: pin?.team,
                              signature: .certificate, satisfiesPinnedRequirement: pin != nil, userID: geteuid())
    }
    func identity(ofBundleAt url: URL, pin: ExtensionCodePin?) throws -> ExtensionCodeIdentity {
        ExtensionCodeIdentity(bundleIdentifier: pin?.identifiers.sorted().first, teamIdentifier: pin?.team,
                              signature: .certificate, satisfiesPinnedRequirement: pin != nil)
    }
    func identityOfCurrentProcess() throws -> ExtensionCodeIdentity {
        ExtensionCodeIdentity(bundleIdentifier: "dev.fnsh.test", teamIdentifier: testTeam,
                              signature: .certificate, satisfiesPinnedRequirement: false)
    }
}

/// Trusts every peer as if both sides were signed by `testTeam`.
let trustingValidator = ExtensionSecurityValidator(policy: .release, inspector: FakeInspector())

// MARK: - Engine

/// Behaves like the controller at its boundary: refuses without touching the
/// camera when recognition is off, models are missing or there is no profile,
/// and reports `.cameraUnavailable` when capture is not allowed.
@Observable
@MainActor
final class FakeEngine: NotchWhoEngineControlling {
    var enabled = true
    var modelsReady = true
    var hasProfile = true
    var isBusy = false
    var isSessionRunning = false
    var phase: NotchWhoPhase = .idle {
        didSet { if phase != oldValue { onPhaseChange?(phase) } }
    }
    @ObservationIgnored var onPhaseChange: ((NotchWhoPhase) -> Void)?
    @ObservationIgnored var captureIsAllowed: @MainActor () -> Bool = { true }

    @ObservationIgnored var testCalls = 0
    @ObservationIgnored var cameraStarts = 0
    @ObservationIgnored var cancelCalls = 0
    @ObservationIgnored var stopCalls = 0

    func testRecognition() async {
        testCalls += 1
        guard enabled, !isBusy else { return }
        guard modelsReady, hasProfile else {
            phase = .authenticationFallback
            return
        }
        guard captureIsAllowed() else {
            phase = .cameraUnavailable
            return
        }
        cameraStarts += 1
        isBusy = true
        isSessionRunning = true
        phase = .initializing
    }

    /// A session the user started in the companion's own window.
    func startWindowSession() {
        cameraStarts += 1
        isBusy = true
        isSessionRunning = true
        phase = .initializing
    }

    /// The engine finishing on its own with `result`.
    func finish(_ result: NotchWhoPhase) {
        phase = result
        isBusy = false
        isSessionRunning = false
    }

    func cancel() {
        cancelCalls += 1
        isBusy = false
        isSessionRunning = false
        phase = .idle
    }

    func stopAndWait() async {
        stopCalls += 1
        cancel()
    }

    func refreshModelStatus() async {}
}

// MARK: - Camera

final class FakeCamera: CameraAuthorizing, @unchecked Sendable {
    private let lock = NSLock()
    private var current: ExtensionPermissionStatus
    private var requests = 0
    /// What the user answers to the prompt.
    var answer = true

    init(_ status: ExtensionPermissionStatus = .granted) { current = status }

    var requestCount: Int { lock.withLock { requests } }
    func set(_ status: ExtensionPermissionStatus) { lock.withLock { current = status } }

    func status() -> ExtensionPermissionStatus { lock.withLock { current } }

    func requestAccess() async -> Bool {
        lock.withLock {
            requests += 1
            guard current == .notDetermined else { return current == .granted }
            current = answer ? .granted : .denied
            return answer
        }
    }
}

// MARK: - Delegate

@MainActor
final class RecordingDelegate: NotchWhoServiceDelegate {
    var screens: [NotchWhoWindowScreen] = []
    var quitRequests = 0
    var problems: [NotchWhoListenProblem] = []

    func notchWhoService(_ service: NotchWhoService, show screen: NotchWhoWindowScreen) { screens.append(screen) }
    func notchWhoServiceShouldQuit(_ service: NotchWhoService) { quitRequests += 1 }
    func notchWhoService(_ service: NotchWhoService, couldNotListen problem: NotchWhoListenProblem) { problems.append(problem) }
}

// MARK: - Clock

/// Time moves only when a test calls `advance`.
final class ManualClock: ExtensionClock, @unchecked Sendable {
    private struct Sleeper {
        var id: UUID
        var deadline: TimeInterval
        var continuation: CheckedContinuation<Void, Error>
    }

    private let lock = NSLock()
    private var current: TimeInterval = 1_000
    private var sleepers: [Sleeper] = []

    var now: TimeInterval { lock.withLock { current } }
    var sleeperCount: Int { lock.withLock { sleepers.count } }

    func sleep(for seconds: TimeInterval) async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                enum Now { case wait, done, cancelled }
                let now: Now = lock.withLock {
                    if Task.isCancelled { return .cancelled }
                    if seconds <= 0 { return .done }
                    sleepers.append(Sleeper(id: id, deadline: current + seconds, continuation: continuation))
                    return .wait
                }
                switch now {
                case .wait: break
                case .done: continuation.resume()
                case .cancelled: continuation.resume(throwing: CancellationError())
                }
            }
        } onCancel: {
            let removed = lock.withLock { () -> Sleeper? in
                guard let index = sleepers.firstIndex(where: { $0.id == id }) else { return nil }
                return sleepers.remove(at: index)
            }
            removed?.continuation.resume(throwing: CancellationError())
        }
    }

    func advance(by seconds: TimeInterval) {
        let due = lock.withLock { () -> [Sleeper] in
            current += seconds
            let due = sleepers.filter { $0.deadline <= current }
            sleepers.removeAll { $0.deadline <= current }
            return due
        }
        due.forEach { $0.continuation.resume() }
    }
}

// MARK: - Waiting

/// Polls `condition` with short real sleeps, letting main-actor work run in between.
@MainActor
@discardableResult
func eventually(_ seconds: TimeInterval = 5, _ condition: @MainActor () -> Bool) async -> Bool {
    let end = Date().addingTimeInterval(seconds)
    while Date() < end {
        if condition() { return true }
        try? await Task.sleep(nanoseconds: 2_000_000)
    }
    return condition()
}

/// Lets queued main-actor tasks run for a moment.
@MainActor
func settle(_ milliseconds: UInt64 = 30) async {
    try? await Task.sleep(nanoseconds: milliseconds * 1_000_000)
}

// MARK: - Host side

/// Everything a connected host received, in order.
final class EventLog: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [ExtensionEvent] = []

    var events: [ExtensionEvent] { lock.withLock { stored } }
    func append(_ event: ExtensionEvent) { lock.withLock { stored.append(event) } }

    func decoded<P: ExtensionPayload>(_ type: P.Type) -> [P] {
        events.filter { $0.carries(type) }.compactMap { try? $0.decode(type) }
    }
    func count(_ topic: String) -> Int { events.filter { $0.topic == topic }.count }
}

/// One service under test, connected (or not) to an in-memory host.
@MainActor
final class Harness {
    let engine = FakeEngine()
    let camera: FakeCamera
    let clock = ManualClock()
    let delegate = RecordingDelegate()
    let service: NotchWhoService
    let received = EventLog()
    /// Every event the service handed to its connection.
    var sent: [ExtensionEvent] = []
    private(set) var host: ExtensionHostConnection?
    private var hostTransport: ExtensionInMemoryTransport?
    private var reader: Task<Void, Never>?

    init(camera: ExtensionPermissionStatus = .granted, idleQuitDelay: TimeInterval = NotchWhoService.idleQuitDelay,
         configure: (FakeEngine) -> Void = { _ in }) {
        self.camera = FakeCamera(camera)
        configure(engine)
        service = NotchWhoService(engine: engine, camera: self.camera, manifest: { try packageManifest() },
                                  validator: trustingValidator,
                                  socketDirectory: { _ in URL(fileURLWithPath: "/nonexistent", isDirectory: true) },
                                  clock: clock, idleQuitDelay: idleQuitDelay)
        service.delegate = delegate
        service.onSend = { [weak self] event in self?.sent.append(event) }
    }

    /// Starts the service without a socket.
    func start() {
        service.start(listening: false)
    }

    /// Starts the service and connects a host over the in-memory transport.
    @discardableResult
    func connect() async throws -> ExtensionHostConnection {
        if service.server == nil { start() }
        let (companionEnd, hostEnd) = ExtensionInMemoryTransport.pair()
        service.accept(companionEnd)
        hostTransport = hostEnd
        let host = try await ExtensionHostConnection.open(
            transport: hostEnd, descriptor: NotchWhoExtension.descriptor, host: testHost, validator: trustingValidator,
            acceptedEventTopics: notchWhoEventTopics)
        self.host = host
        let received = received
        reader = Task {
            for await event in host.events { received.append(event) }
        }
        await eventually { self.service.isHostConnected }
        return host
    }

    /// The host vanishes without a goodbye, as when it crashes.
    func dropHost() {
        hostTransport?.close()
    }

    func send(_ action: NotchWhoCommand.Action) throws {
        try host?.send(ExtensionCommand(NotchWhoCommand(action: action)))
    }

    func send(_ action: ExtensionLifecycleCommand.Action, permission: ExtensionPermission? = nil) throws {
        try host?.send(ExtensionCommand(ExtensionLifecycleCommand(action: action, permission: permission)))
    }

    func phases() -> [NotchWhoPhaseEvent] { received.decoded(NotchWhoPhaseEvent.self) }
    func statuses() -> [NotchWhoStatusEvent] { received.decoded(NotchWhoStatusEvent.self) }
    func reports() -> [ExtensionStatusReport] { received.decoded(ExtensionStatusReport.self) }
    func requests() -> [ExtensionActivityRequest] { received.decoded(ExtensionActivityRequest.self) }
    func ends() -> [ExtensionActivityEnd] { received.decoded(ExtensionActivityEnd.self) }

    func tearDown() async {
        reader?.cancel()
        await service.stop()
        await host?.close(.hostQuit)
    }
}

/// A fresh private folder with a short path, so the socket path fits `sun_path`.
func shortTemporaryDirectory() throws -> URL {
    let base = FileManager.default.temporaryDirectory.appendingPathComponent("nwt.XXXXXX").path
    var template = Array(base.utf8CString)
    guard let made = mkdtemp(&template) else { throw ExtensionSocketError.system(call: "mkdtemp", code: errno) }
    return URL(fileURLWithPath: String(cString: made), isDirectory: true)
}
