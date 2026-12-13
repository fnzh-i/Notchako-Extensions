import Darwin
import Foundation
import NotchakoExtensionKit
@testable import NotchakoExtensionRuntime
import XCTest

// MARK: - Fixtures

let testTeam = "ABCDE12345"

let testDescriptor = ExtensionDescriptor(
    id: "dev.fnsh.test", bundleIdentifier: "dev.fnsh.test", displayName: "Test", summary: "A test companion.",
    socketName: "t", urlScheme: "notchako-test", capabilities: [.statusEvents], permissions: [.camera],
    supportedAPIVersions: 1...1, minimumVersion: ExtensionVersion(1, 0, 0), isExperimental: false, symbolName: "star")

let testHost = ExtensionHostIdentity(bundleIdentifier: "dev.fnsh.notchako", version: ExtensionVersion(2, 0, 0))

func testManifest(id: ExtensionIdentifier = "dev.fnsh.test", version: ExtensionVersion = ExtensionVersion(1, 0, 0),
                  apiVersion: Int = 1, minimumHostVersion: ExtensionVersion? = nil) -> ExtensionManifest {
    ExtensionManifest(id: id, name: "Test", version: version, apiVersion: apiVersion, publisher: "fnsh",
                      capabilities: [.statusEvents], permissions: [.camera], minimumHostVersion: minimumHostVersion)
}

let readyStatus = ExtensionStatusReport(state: .ready, permissions: [.camera: .granted])

// MARK: - Code identities

/// Answers with fixed identities instead of asking Security.framework.
struct FakeInspector: ExtensionCodeInspecting {
    var own: ExtensionCodeIdentity?
    var peer: @Sendable (ExtensionPeerCredentials, ExtensionCodePin?) -> ExtensionCodeIdentity
    var bundle: @Sendable (URL, ExtensionCodePin?) -> ExtensionCodeIdentity

    func identity(ofPeer peer: ExtensionPeerCredentials, pin: ExtensionCodePin?) throws -> ExtensionCodeIdentity {
        self.peer(peer, pin)
    }
    func identity(ofBundleAt url: URL, pin: ExtensionCodePin?) throws -> ExtensionCodeIdentity { bundle(url, pin) }
    func identityOfCurrentProcess() throws -> ExtensionCodeIdentity {
        guard let own else { throw ExtensionError.untrusted(.peerUnavailable) }
        return own
    }

    /// A properly signed app of the pinned team with the first allowed identifier.
    static func signed(_ pin: ExtensionCodePin?, userID: uid_t? = geteuid()) -> ExtensionCodeIdentity {
        ExtensionCodeIdentity(bundleIdentifier: pin?.identifiers.sorted().first, teamIdentifier: pin?.team,
                              signature: .certificate, satisfiesPinnedRequirement: pin != nil, userID: userID)
    }

    /// Trusts every peer and bundle, as if both sides were signed by `testTeam`.
    static let trusting = FakeInspector(
        own: ExtensionCodeIdentity(bundleIdentifier: "dev.fnsh.notchako", teamIdentifier: testTeam,
                                   signature: .certificate, satisfiesPinnedRequirement: false),
        peer: { _, pin in signed(pin) }, bundle: { _, pin in signed(pin, userID: nil) })

    /// Every peer and bundle is unsigned.
    static let unsignedPeers = FakeInspector(
        own: trusting.own,
        peer: { credentials, _ in ExtensionCodeIdentity(bundleIdentifier: nil, teamIdentifier: nil, signature: .unsigned,
                                                        satisfiesPinnedRequirement: false, userID: credentials.userID) },
        bundle: { _, _ in ExtensionCodeIdentity(bundleIdentifier: nil, teamIdentifier: nil, signature: .unsigned,
                                                satisfiesPinnedRequirement: false) })
}

let trustingValidator = ExtensionSecurityValidator(policy: .release, inspector: FakeInspector.trusting)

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

/// Polls `condition` with short real sleeps. Tests only.
@discardableResult
func waitUntil(timeout: TimeInterval = 5, _ condition: @Sendable () async -> Bool) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if await condition() { return true }
        try? await Task.sleep(nanoseconds: 2_000_000)
    }
    return await condition()
}

/// Advances `clock` in steps, letting tasks run between steps, until `condition` holds.
@discardableResult
func advance(_ clock: ManualClock, step: TimeInterval, maximumSteps: Int = 400,
             until condition: @Sendable () async -> Bool) async -> Bool {
    for _ in 0..<maximumSteps {
        if await condition() { return true }
        clock.advance(by: step)
        try? await Task.sleep(nanoseconds: 2_000_000)
    }
    return await condition()
}

final class Box<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value
    init(_ value: Value) { stored = value }
    var value: Value {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
    func mutate(_ body: (inout Value) -> Void) { lock.withLock { body(&stored) } }
}

// MARK: - Folders

/// A fresh private folder with a short path, so socket paths fit `sun_path`.
func shortTemporaryDirectory() throws -> URL {
    let base = FileManager.default.temporaryDirectory.appendingPathComponent("nk.XXXXXX").path
    var template = Array(base.utf8CString)
    guard let made = mkdtemp(&template) else { throw ExtensionSocketError.system(call: "mkdtemp", code: errno) }
    let url = URL(fileURLWithPath: String(cString: made), isDirectory: true)
    XCTAssertLessThan(url.path.utf8.count + 16, ExtensionSocketAddress.capacity)
    return url
}

func removeDirectory(_ url: URL) {
    _ = chmod(url.path, 0o700)
    try? FileManager.default.removeItem(at: url)
}

// MARK: - Raw peers

/// Speaks frames by hand, to play a misbehaving peer.
final class RawPeer: @unchecked Sendable {
    let transport: any ExtensionTransport
    private var reader = ExtensionFrameReader()
    var sequence: UInt64 = 0

    init(_ transport: any ExtensionTransport) { self.transport = transport }

    func read() async throws -> ExtensionFrame { try await reader.next(from: transport) }

    func send(_ kind: ExtensionFrame.Kind, session: UUID, sequence explicit: UInt64? = nil, topic: String = "",
              payload: Data = Data()) async throws {
        let value = explicit ?? (sequence + 1)
        sequence = max(sequence, value)
        try await sendFrame(ExtensionFrame(kind: kind, session: session, sequence: value, topic: topic, payload: payload),
                            on: transport)
    }

    /// Reads the host's hello and answers with a welcome. Returns the session.
    func acceptHello(manifest: ExtensionManifest = testManifest(), status: ExtensionStatusReport = readyStatus) async throws -> UUID {
        let hello = try await read()
        XCTAssertEqual(hello.kind, .hello)
        let session = UUID()
        let welcome = ExtensionWelcome(session: session, wireVersion: 1, manifest: manifest, status: status)
        try await send(.welcome, session: session, topic: ExtensionWelcome.topic, payload: try ExtensionJSON.encode(welcome))
        return session
    }
}

/// A host connection opened over an in-memory pair against a raw companion.
func openAgainstRawCompanion(options: ExtensionConnectionOptions = ExtensionConnectionOptions(),
                             topics: Set<String> = ExtensionKitTopics.events.union(["test.levels", "test.other"]),
                             capacity: Int = 64 * 1024) async throws
    -> (ExtensionHostConnection, RawPeer, UUID) {
    let (hostEnd, companionEnd) = ExtensionInMemoryTransport.pair(capacity: capacity)
    let raw = RawPeer(companionEnd)
    async let session = raw.acceptHello()
    let connection = try await ExtensionHostConnection.open(transport: hostEnd, descriptor: testDescriptor, host: testHost,
                                                            validator: trustingValidator, acceptedEventTopics: topics,
                                                            options: options)
    return (connection, raw, try await session)
}

func makeServer(directory: URL = URL(fileURLWithPath: "unused-socket-folder"), manifest: ExtensionManifest = testManifest(),
                validator: ExtensionSecurityValidator = trustingValidator,
                topics: Set<String> = ExtensionKitTopics.commands.union(["test.command"]),
                options: ExtensionConnectionOptions = ExtensionConnectionOptions(),
                onHostConnected: @escaping @Sendable (ExtensionCompanionServer.HostInfo) -> Void = { _ in },
                onHostGone: @escaping @Sendable (ExtensionConnectionEnd) -> Void = { _ in }) -> ExtensionCompanionServer {
    ExtensionCompanionServer(manifest: manifest, socketName: testDescriptor.socketName, directory: directory,
                             validator: validator, status: readyStatus, acceptedCommandTopics: topics, options: options,
                             onHostConnected: onHostConnected, onHostGone: onHostGone)
}

/// Opens a host connection to `server` over an in-memory pair.
func openInMemory(to server: ExtensionCompanionServer, descriptor: ExtensionDescriptor = testDescriptor,
                  host: ExtensionHostIdentity = testHost,
                  topics: Set<String> = ExtensionKitTopics.events.union(["test.levels", "test.other"]),
                  options: ExtensionConnectionOptions = ExtensionConnectionOptions(),
                  capacity: Int = 64 * 1024) async throws -> ExtensionHostConnection {
    let (hostEnd, companionEnd) = ExtensionInMemoryTransport.pair(capacity: capacity)
    server.accept(companionEnd)
    return try await ExtensionHostConnection.open(transport: hostEnd, descriptor: descriptor, host: host,
                                                  validator: trustingValidator, acceptedEventTopics: topics, options: options)
}

func assertThrows<T>(_ expected: ExtensionError, file: StaticString = #filePath, line: UInt = #line,
                     _ body: () async throws -> T) async {
    do {
        _ = try await body()
        XCTFail("Expected \(expected)", file: file, line: line)
    } catch {
        XCTAssertEqual(error as? ExtensionError, expected, file: file, line: line)
    }
}
