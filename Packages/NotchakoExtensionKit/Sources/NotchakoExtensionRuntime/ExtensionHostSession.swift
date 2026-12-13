import Foundation
import NotchakoExtensionKit

/// Starts a companion. The host implements it with
/// `NSWorkspace.open(_:withApplicationAt:configuration:)`, without activating
/// the app, on the bundle discovery just checked.
public protocol ExtensionLaunching: Sendable {
    /// - Parameters:
    ///   - url: the checked app bundle.
    ///   - backgroundURL: `<scheme>://background`, so the companion starts without a window.
    func launchApplication(at url: URL, backgroundURL: URL) async throws
}

/// Opens a transport to a companion's socket. The default uses Unix domain
/// sockets; tests can substitute their own.
public protocol ExtensionConnecting: Sendable {
    /// Throws `ExtensionSocketError.nothingListening` when the companion is not running.
    func connect(directory: URL, socketName: String) throws -> any ExtensionTransport
}

public struct ExtensionSocketConnector: ExtensionConnecting {
    public init() {}
    public func connect(directory: URL, socketName: String) throws -> any ExtensionTransport {
        try ExtensionSocketTransport.connect(directory: directory, socketName: socketName)
    }
}

/// What a session reports to the host, in order.
public enum ExtensionSessionEvent: Equatable, Sendable {
    case connected(manifest: ExtensionManifest, status: ExtensionStatusReport)
    case event(ExtensionEvent)
    /// The host drops every activity of the old connection when it sees this.
    case disconnected(ExtensionConnectionEnd)
}

/// Ties discovery, the signature check, launching, connecting and the
/// registry together for one extension, so the host app only says when the
/// companion is needed.
///
/// No timer, socket or task exists until `ensureConnected` is called. After a
/// lost connection it reconnects with capped exponential backoff, a few times
/// at most, and only while `isNeeded` still says yes.
public actor ExtensionHostSession {
    public nonisolated let descriptor: ExtensionDescriptor
    /// Every connection's events, plus connect and disconnect markers.
    public nonisolated let events: ExtensionMessageStream<ExtensionSessionEvent>

    private let host: ExtensionHostIdentity
    private let registry: ExtensionRegistry
    private let discovery: ExtensionDiscovery
    private let launcher: any ExtensionLaunching
    private let validator: ExtensionSecurityValidator
    private let connector: any ExtensionConnecting
    private let socketDirectory: @Sendable () throws -> URL
    private let acceptedEventTopics: Set<String>
    private let options: ExtensionConnectionOptions
    private let isNeeded: @Sendable () async -> Bool

    private var connection: ExtensionHostConnection?
    private var pending: Task<ExtensionHostConnection, Error>?
    private var reconnect: Task<Void, Never>?
    private var closingByCaller = false

    /// - Parameters:
    ///   - socketDirectory: usually `{ try ExtensionSocketDirectory.resolve(teamIdentifier: validator.ownTeamIdentifier) }`.
    ///   - isNeeded: asked before every reconnect attempt.
    public init(descriptor: ExtensionDescriptor, host: ExtensionHostIdentity, registry: ExtensionRegistry,
                locator: any ExtensionLocating, launcher: any ExtensionLaunching, validator: ExtensionSecurityValidator,
                socketDirectory: @escaping @Sendable () throws -> URL,
                acceptedEventTopics: Set<String> = ExtensionKitTopics.events,
                options: ExtensionConnectionOptions = ExtensionConnectionOptions(),
                connector: any ExtensionConnecting = ExtensionSocketConnector(),
                isNeeded: @escaping @Sendable () async -> Bool) {
        self.descriptor = descriptor
        self.host = host
        self.registry = registry
        discovery = ExtensionDiscovery(locator: locator, validator: validator, hostVersion: host.version)
        self.launcher = launcher
        self.validator = validator
        self.connector = connector
        self.socketDirectory = socketDirectory
        self.acceptedEventTopics = acceptedEventTopics.union([ExtensionStatusReport.topic])
        self.options = options
        self.isNeeded = isNeeded
        events = ExtensionMessageStream(capacity: options.incomingQueueLimit)
    }

    /// The live connection, if any.
    public var currentConnection: ExtensionHostConnection? {
        guard let connection, connection.currentEnd == nil else { return nil }
        return connection
    }

    /// Discovers, checks the signature on disk, launches when nothing is
    /// listening, connects (retrying until `ExtensionRuntime.launchTimeout`)
    /// and completes the handshake. Concurrent callers share one attempt.
    @discardableResult
    public func ensureConnected() async throws -> ExtensionHostConnection {
        if let live = currentConnection { return live }
        if let pending { return try await pending.value }
        closingByCaller = false
        let attempt = Task { try await self.establish() }
        pending = attempt
        defer { pending = nil }
        return try await attempt.value
    }

    /// Queues a command on the live connection. Throws `.disconnected` without one.
    public func send(_ command: ExtensionCommand, replaceable: Bool = false) throws {
        guard let live = currentConnection else { throw ExtensionError.disconnected }
        try live.send(command, replaceable: replaceable)
    }

    /// Says goodbye and stops reconnecting. The next `ensureConnected` starts over.
    public func disconnect(_ reason: ExtensionGoodbye.Reason) async {
        closingByCaller = true
        reconnect?.cancel()
        reconnect = nil
        if let connection { await connection.close(reason) }
    }

    /// True while a reconnect is scheduled.
    public var isReconnecting: Bool { reconnect != nil }

    /// Decodes and validates a typed event from `events`. A failure is counted
    /// against the live connection (`ExtensionRuntime.violationLimit` of them
    /// close it) and returns `nil`. Use it instead of `try? event.decode`.
    public func decode<P: ExtensionPayload>(_ event: ExtensionEvent, as type: P.Type) -> P? {
        do { return try event.decode(type) } catch {
            reportSchemaFailure()
            return nil
        }
    }

    /// Counts an event on a known topic that the host could not use against
    /// the live connection.
    public func reportSchemaFailure() {
        currentConnection?.reportSchemaFailure()
    }

    // MARK: Steps

    private func establish() async throws -> ExtensionHostConnection {
        let id = descriptor.id
        registry.setLink(id, .connecting)
        do {
            let found: ExtensionDiscoveryRecord
            do {
                found = try await discovery.discover(descriptor)
                registry.applyDiscovery(id, .success(found))
            } catch {
                let failure = (error as? ExtensionError) ?? .unavailable("The extension could not be found.")
                registry.applyDiscovery(id, .failure(failure))
                throw failure
            }
            if let reason = found.compatibility.failureReason { throw ExtensionError.incompatible(reason) }

            let transport = try await reach(found.location)
            let live: ExtensionHostConnection
            do {
                live = try await ExtensionHostConnection.open(transport: transport, descriptor: descriptor, host: host,
                                                              validator: validator, acceptedEventTopics: acceptedEventTopics,
                                                              options: options)
            } catch ExtensionError.untrusted {
                // The app on disk just passed, so whatever answered on its
                // socket is something else in its place.
                throw ExtensionError.untrusted(.unexpectedPeer)
            }
            connection = live
            reconnect?.cancel()
            reconnect = nil
            registry.clearFailure(id)
            registry.setManifest(id, live.manifest)
            registry.setStatus(id, live.initialStatus)
            registry.setLink(id, .connected)
            Task { await self.forward(live) }
            return live
        } catch {
            let failure = (error as? ExtensionError) ?? .connectionFailed("The extension could not be reached.")
            registry.setLink(id, .idle)
            switch failure {
            case .untrusted(.unexpectedPeer):
                registry.setFailure(id, failure)
            case .notInstalled, .untrusted:
                // Discovery has recorded these already.
                break
            case .incompatible(let reason):
                registry.setCompatibility(id, ExtensionCompatibility(failing: reason))
            default:
                registry.setFailure(id, failure)
            }
            throw failure
        }
    }

    /// Connects, starting the companion first when nothing is listening.
    private func reach(_ location: URL) async throws -> any ExtensionTransport {
        let directory = try socketDirectory()
        do {
            return try connectOnce(directory)
        } catch ExtensionSocketError.nothingListening {}

        let backgroundURL = URL(string: "\(descriptor.urlScheme)://\(NotchakoHost.backgroundLaunchHost)")!
        do {
            try await launcher.launchApplication(at: location, backgroundURL: backgroundURL)
        } catch {
            throw ExtensionError.launchFailed((error as? LocalizedError)?.errorDescription ?? "The app did not open.")
        }

        let clock = options.clock
        let deadline = clock.now + ExtensionRuntime.launchTimeout
        while true {
            try await clock.sleep(for: ExtensionRuntime.connectRetryInterval)
            do {
                return try connectOnce(directory)
            } catch ExtensionSocketError.nothingListening {
                if clock.now >= deadline { throw ExtensionError.timeout(.launch) }
            }
        }
    }

    private func connectOnce(_ directory: URL) throws -> any ExtensionTransport {
        do {
            return try connector.connect(directory: directory, socketName: descriptor.socketName)
        } catch ExtensionSocketError.nothingListening {
            throw ExtensionSocketError.nothingListening
        } catch let error as ExtensionSocketError {
            throw error.asExtensionError
        }
    }

    /// Passes one connection's events on, keeps the registry's status current,
    /// and cleans up when the connection ends.
    private nonisolated func forward(_ live: ExtensionHostConnection) async {
        await events.push(.connected(manifest: live.manifest, status: live.initialStatus))
        for await event in live.events {
            if event.topic == ExtensionStatusReport.topic {
                guard let report = live.decode(event, as: ExtensionStatusReport.self) else { continue }
                registry.setStatus(descriptor.id, report)
            }
            await events.push(.event(event))
        }
        let end = await live.end
        await events.push(.disconnected(end))
        await ended(live, end)
    }

    private func ended(_ live: ExtensionHostConnection, _ end: ExtensionConnectionEnd) {
        guard connection === live else { return }
        connection = nil
        let id = descriptor.id
        switch end {
        case .goodbye:
            registry.setLink(id, .idle)
        case .lost(let error):
            registry.setLink(id, .lost)
            registry.setLastError(id, error)
            if !closingByCaller { scheduleReconnect() }
        }
    }

    private func scheduleReconnect() {
        reconnect?.cancel()
        let clock = options.clock
        reconnect = Task {
            var delay = ExtensionRuntime.reconnectBaseDelay
            for _ in 0..<ExtensionRuntime.reconnectAttempts {
                do { try await clock.sleep(for: delay) } catch { return }
                guard await self.isNeeded() else {
                    if !Task.isCancelled { self.stopReconnecting(idle: true) }
                    return
                }
                if Task.isCancelled { return }
                if (try? await self.ensureConnected()) != nil { return }
                delay = min(delay * 2, ExtensionRuntime.reconnectMaximumDelay)
            }
            if !Task.isCancelled { self.stopReconnecting(idle: false) }
        }
    }

    private func stopReconnecting(idle: Bool) {
        reconnect = nil
        // Nobody needs it any more: the companion is simply not running.
        if idle, connection == nil { registry.setLink(descriptor.id, .idle) }
    }
}
