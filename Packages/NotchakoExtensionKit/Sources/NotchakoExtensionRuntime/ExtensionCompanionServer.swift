import Foundation
import NotchakoExtensionKit
import os

/// The companion's end: owns the listening socket and serves one host at a time.
///
/// Every peer's signature is checked before anything is read from it. A
/// second connection while a host is connected gets `reject busy`.
public final class ExtensionCompanionServer: Sendable {
    /// The host that completed the handshake.
    public struct HostInfo: Equatable, Sendable {
        public var identity: ExtensionCodeIdentity
        public var hello: ExtensionHello
        public var session: UUID
    }

    private struct State {
        var status: ExtensionStatusReport
        var listener: ExtensionSocketListener?
        /// A host is handshaking or connected.
        var slotTaken = false
        var channel: ExtensionChannel<ExtensionCommand>?
        var host: HostInfo?
        var stopped = false
    }

    public let manifest: ExtensionManifest
    public let socketName: String
    public let directory: URL
    public let validator: ExtensionSecurityValidator
    public let acceptedCommandTopics: Set<String>
    public let options: ExtensionConnectionOptions
    /// Commands from the connected host, in order. One stream for the server's
    /// whole life; commands still waiting when a connection is lost (not
    /// closed with a goodbye) are dropped.
    public let commands: ExtensionMessageStream<ExtensionCommand>

    private let onHostConnected: @Sendable (HostInfo) -> Void
    private let onHostGone: @Sendable (ExtensionConnectionEnd) -> Void
    private let state: OSAllocatedUnfairLock<State>

    /// - Parameters:
    ///   - manifest: sent in every welcome; its `id` should equal the descriptor's.
    ///   - socketName: the descriptor's `socketName`.
    ///   - directory: from `ExtensionSocketDirectory.resolve`.
    ///   - validator: checks each host against `NotchakoHost.bundleIdentifiers`.
    ///   - status: the report the first welcome carries; change it with `updateStatus`.
    public init(manifest: ExtensionManifest, socketName: String, directory: URL,
                validator: ExtensionSecurityValidator, status: ExtensionStatusReport,
                acceptedCommandTopics: Set<String> = ExtensionKitTopics.commands,
                options: ExtensionConnectionOptions = ExtensionConnectionOptions(),
                onHostConnected: @escaping @Sendable (HostInfo) -> Void = { _ in },
                onHostGone: @escaping @Sendable (ExtensionConnectionEnd) -> Void = { _ in }) {
        self.manifest = manifest
        self.socketName = socketName
        self.directory = directory
        self.validator = validator
        self.acceptedCommandTopics = acceptedCommandTopics
        self.options = options
        self.onHostConnected = onHostConnected
        self.onHostGone = onHostGone
        commands = ExtensionMessageStream(capacity: options.incomingQueueLimit)
        state = OSAllocatedUnfairLock(uncheckedState: State(status: status))
    }

    /// Binds the socket and starts accepting. Throws
    /// `ExtensionSocketError.alreadyListening` when another copy is running,
    /// which is the companion's cue to hand over and quit, and
    /// `.socketOccupiedByUntrustedProcess` when whatever listens on the socket
    /// is not signed like this app, which the companion should report.
    public func start() throws {
        let validator = validator
        let ownIdentifier = (try? validator.inspector.identityOfCurrentProcess())?.bundleIdentifier ?? manifest.id.rawValue
        let listener = try ExtensionSocketListener(directory: directory, socketName: socketName) { occupant in
            do {
                try validator.validatePeer(occupant, allowedIdentifiers: [ownIdentifier])
                return true
            } catch ExtensionError.untrusted(.hostUnsigned) {
                // Without a team of its own this copy cannot judge anyone, and
                // cannot serve a host either; treat it as the usual second copy.
                return true
            } catch {
                return false
            }
        }
        let accepted = state.withLock { state -> Bool in
            guard !state.stopped, state.listener == nil else { return false }
            state.listener = listener
            return true
        }
        guard accepted else {
            listener.close()
            return
        }
        listener.start { [weak self] transport in
            guard let self else { transport.close(); return }
            self.accept(transport)
        }
    }

    /// Serves a connection that arrived some other way (tests use the
    /// in-memory transport). The listener calls this for every socket.
    public func accept(_ transport: any ExtensionTransport) {
        Task { await self.serve(transport) }
    }

    /// Says goodbye to the host, stops listening and removes the socket file.
    public func stop(_ reason: ExtensionGoodbye.Reason = .shutdown) async {
        let (listener, channel) = state.withLock { state in
            state.stopped = true
            defer { state.listener = nil }
            return (state.listener, state.channel)
        }
        listener?.close()
        await channel?.close(reason)
        commands.finish()
    }

    /// Ends the current host's connection with a goodbye but keeps listening.
    public func disconnectHost(_ reason: ExtensionGoodbye.Reason) async {
        await state.withLock { $0.channel }?.close(reason)
    }

    public var isHostConnected: Bool { state.withLock { $0.channel != nil } }
    public var host: HostInfo? { state.withLock { $0.host } }
    public var status: ExtensionStatusReport { state.withLock { $0.status } }

    /// Queues an event for the connected host. Never waits. Throws
    /// `.disconnected` when no host is connected.
    public func send(_ event: ExtensionEvent, replaceable: Bool = false) throws {
        guard let channel = state.withLock({ $0.channel }) else { throw ExtensionError.disconnected }
        try channel.enqueue(topic: event.topic, payload: event.payload, replaceable: replaceable)
    }

    /// Events queued for the host and not written yet; 0 without a host.
    public var queuedOutgoingCount: Int { state.withLock { $0.channel }?.pendingOutgoingCount ?? 0 }

    /// Stores a new status for later welcomes and sends it to the connected
    /// host. An unsent older report is replaced.
    public func updateStatus(_ report: ExtensionStatusReport) {
        let channel = state.withLock { state in
            state.status = report
            return state.channel
        }
        guard let channel, let event = try? ExtensionEvent(report) else { return }
        try? channel.enqueue(topic: event.topic, payload: event.payload, replaceable: true)
    }

    /// Call when a command on a known topic fails to decode or validate.
    public func reportSchemaFailure() {
        state.withLock { $0.channel }?.reportSchemaFailure()
    }

    /// Decodes and validates a typed command. A failure is counted against the
    /// current connection and returns `nil`.
    public func decode<P: ExtensionPayload>(_ command: ExtensionCommand, as type: P.Type) -> P? {
        do { return try command.decode(type) } catch {
            reportSchemaFailure()
            return nil
        }
    }

    // MARK: Handshake

    private func serve(_ transport: any ExtensionTransport) async {
        // The peer is checked before a single byte is read from it.
        let identity: ExtensionCodeIdentity
        do { identity = try validator.validateHost(transport.peer) } catch {
            transport.close()
            return
        }

        let claimed = state.withLock { state -> Bool in
            guard !state.stopped, !state.slotTaken else { return false }
            state.slotTaken = true
            return true
        }
        guard claimed else {
            await reject(transport, .busy, "Another Notchako is already connected.")
            return
        }

        do {
            var reader = ExtensionFrameReader()
            let frame = try await withDeadline(options.handshakeTimeout, clock: options.clock,
                                               timeoutError: ExtensionError.timeout(.handshake),
                                               onTimeout: { transport.close() }) {
                try await reader.next(from: transport)
            }
            guard frame.kind == .hello, frame.topic == ExtensionHello.topic,
                  frame.session == ExtensionFrame.noSession, frame.sequence >= 1 else {
                throw Refusal(code: .malformed, message: "Expected a hello.")
            }
            let hello: ExtensionHello
            do {
                hello = try ExtensionJSON.decode(ExtensionHello.self, from: frame.payload)
                try hello.validate()
            } catch {
                throw Refusal(code: .malformed, message: "The hello is not valid.")
            }
            let wire = hello.wireVersions.clamped(to: ExtensionWire.supportedVersions)
            guard hello.wireVersions.overlaps(ExtensionWire.supportedVersions) else {
                throw Refusal(code: .unsupportedWireVersion, message: "No wire version in common.")
            }
            guard hello.apiVersions.contains(manifest.apiVersion) else {
                throw Refusal(code: .unsupportedAPIVersion, message: "No API version in common.")
            }

            let session = Self.freshSession()
            let welcome = ExtensionWelcome(session: session, wireVersion: wire.upperBound, manifest: manifest,
                                           status: state.withLock { $0.status })
            let welcomeFrame = ExtensionFrame(kind: .welcome, session: session, sequence: 1,
                                              topic: ExtensionWelcome.topic, payload: try ExtensionJSON.encode(welcome))

            let channel = ExtensionChannel<ExtensionCommand>(
                transport: transport, role: .companion, session: session, lastSent: 1, lastReceived: frame.sequence,
                acceptedTopics: acceptedCommandTopics, options: options, inbound: commands, finishesInbound: false,
                makeInbound: { ExtensionCommand(topic: $0, payload: $1) },
                onEnd: { [weak self] end in self?.hostGone(session: session, end: end) })
            let info = HostInfo(identity: identity, hello: hello, session: session)
            try await sendFrame(welcomeFrame, on: transport)
            let stillWanted = state.withLock { state -> Bool in
                guard !state.stopped else { return false }
                state.channel = channel
                state.host = info
                return true
            }
            guard stillWanted else { throw ExtensionError.disconnected }
            channel.start(reader: reader)
            onHostConnected(info)
        } catch let refusal as Refusal {
            await reject(transport, refusal.code, refusal.message)
            releaseSlot()
        } catch {
            transport.close()
            releaseSlot()
        }
    }

    private struct Refusal: Error {
        var code: ExtensionError.RejectionCode
        var message: String
    }

    private func reject(_ transport: any ExtensionTransport, _ code: ExtensionError.RejectionCode, _ message: String) async {
        let rejection = ExtensionRejection(code: code, message: message)
        if let payload = try? ExtensionJSON.encode(rejection) {
            let frame = ExtensionFrame(kind: .reject, session: ExtensionFrame.noSession, sequence: 1,
                                       topic: ExtensionRejection.topic, payload: payload)
            _ = try? await withDeadline(options.goodbyeTimeout, clock: options.clock,
                                        timeoutError: ExtensionError.timeout(.response),
                                        onTimeout: { transport.close() }) {
                try await sendFrame(frame, on: transport)
            }
        }
        transport.close()
    }

    private func releaseSlot() {
        state.withLock { state in
            if state.channel == nil { state.slotTaken = false }
        }
    }

    private func hostGone(session: UUID, end: ExtensionConnectionEnd) {
        let wasCurrent = state.withLock { state -> Bool in
            guard state.channel?.session == session else { return false }
            state.channel = nil
            state.host = nil
            state.slotTaken = false
            return true
        }
        guard wasCurrent else { return }
        // After a goodbye the host's last commands (for example shutdown) still
        // count. After a fault they are dropped.
        if case .lost = end { commands.discardBuffered() }
        onHostGone(end)
    }

    private static func freshSession() -> UUID {
        while true {
            let session = UUID()
            if session != ExtensionFrame.noSession { return session }
        }
    }
}
