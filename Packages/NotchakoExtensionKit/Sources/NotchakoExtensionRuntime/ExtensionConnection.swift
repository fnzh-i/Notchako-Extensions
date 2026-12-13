import Foundation
import NotchakoExtensionKit

/// The host's end of one connection to a companion.
///
/// Created by `open`, which checks the peer's signature, says hello and waits
/// for the welcome. Afterwards events arrive on `events`, commands go out with
/// `send`, and the connection ends exactly once (`end`).
public final class ExtensionHostConnection: Sendable {
    public let descriptor: ExtensionDescriptor
    /// The companion's manifest from its welcome. Display metadata only.
    public let manifest: ExtensionManifest
    /// The companion's status from its welcome.
    public let initialStatus: ExtensionStatusReport
    public let session: UUID
    /// The peer's verified code identity.
    public let peerIdentity: ExtensionCodeIdentity

    let channel: ExtensionChannel<ExtensionEvent>

    /// Events with an accepted topic, in order. Finishes when the connection ends.
    public var events: ExtensionMessageStream<ExtensionEvent> { channel.inbound }

    private init(descriptor: ExtensionDescriptor, manifest: ExtensionManifest, initialStatus: ExtensionStatusReport,
                 session: UUID, peerIdentity: ExtensionCodeIdentity, channel: ExtensionChannel<ExtensionEvent>) {
        self.descriptor = descriptor
        self.manifest = manifest
        self.initialStatus = initialStatus
        self.session = session
        self.peerIdentity = peerIdentity
        self.channel = channel
    }

    /// Runs the host side of the handshake on a connected transport.
    ///
    /// Throws `ExtensionError.untrusted` for a peer that fails the signature
    /// check, `.rejected` when the companion refuses, `.timeout(.handshake)`
    /// when it stays silent, `.incompatible` when its manifest names another
    /// extension or `ExtensionCompatibility.evaluate` says no (map it back with
    /// `ExtensionCompatibility(failing:)`), and `.protocolViolation` for
    /// anything malformed. The transport is closed whenever this throws.
    public static func open(transport: any ExtensionTransport, descriptor: ExtensionDescriptor,
                            host: ExtensionHostIdentity, validator: ExtensionSecurityValidator,
                            acceptedEventTopics: Set<String> = ExtensionKitTopics.events,
                            options: ExtensionConnectionOptions = ExtensionConnectionOptions(),
                            onEnd: @escaping @Sendable (ExtensionConnectionEnd) -> Void = { _ in }) async throws
        -> ExtensionHostConnection {
        do {
            let identity = try validator.validateCompanion(transport.peer, descriptor: descriptor)

            let hello = ExtensionHello(hostBundleIdentifier: host.bundleIdentifier, hostVersion: host.version,
                                       apiVersions: descriptor.supportedAPIVersions)
            let helloFrame = ExtensionFrame(kind: .hello, session: ExtensionFrame.noSession, sequence: 1,
                                            topic: ExtensionHello.topic, payload: try ExtensionJSON.encode(hello))
            var reader = ExtensionFrameReader()
            let (frame, welcome) = try await withDeadline(options.handshakeTimeout, clock: options.clock,
                                                          timeoutError: ExtensionError.timeout(.handshake),
                                                          onTimeout: { transport.close() }) {
                // A companion that refuses (busy, for one) may answer and close
                // before the hello is written. Its rejection is still worth reading.
                var sendFailure: (any Error)?
                do { try await sendFrame(helloFrame, on: transport) } catch { sendFailure = error }
                let frame: ExtensionFrame
                do { frame = try await reader.next(from: transport) } catch { throw sendFailure ?? error }
                if let sendFailure, frame.kind != .reject { throw sendFailure }
                return (frame, try Self.welcome(from: frame))
            }

            guard welcome.manifest.id == descriptor.id else { throw ExtensionError.incompatible(.identifierMismatch) }
            let compatibility = ExtensionCompatibility.evaluate(manifest: welcome.manifest, descriptor: descriptor,
                                                                hostVersion: host.version)
            if let reason = compatibility.failureReason {
                let goodbye = ExtensionFrame(kind: .goodbye, session: welcome.session, sequence: 2,
                                             topic: ExtensionGoodbye.topic,
                                             payload: (try? ExtensionJSON.encode(ExtensionGoodbye(reason: .other))) ?? Data())
                try? await sendFrame(goodbye, on: transport)
                throw ExtensionError.incompatible(reason)
            }

            let channel = ExtensionChannel<ExtensionEvent>(
                transport: transport, role: .host, session: welcome.session, lastSent: 1, lastReceived: frame.sequence,
                acceptedTopics: acceptedEventTopics, options: options,
                inbound: ExtensionMessageStream(capacity: options.incomingQueueLimit), finishesInbound: true,
                makeInbound: { ExtensionEvent(topic: $0, payload: $1) }, onEnd: onEnd)
            let connection = ExtensionHostConnection(descriptor: descriptor, manifest: welcome.manifest,
                                                     initialStatus: welcome.status, session: welcome.session,
                                                     peerIdentity: identity, channel: channel)
            channel.start(reader: reader)
            return connection
        } catch {
            transport.close()
            throw (error as? ExtensionError) ?? .connectionFailed("The handshake failed.")
        }
    }

    /// The first frame from the companion must be a welcome or a rejection.
    private static func welcome(from frame: ExtensionFrame) throws -> ExtensionWelcome {
        switch frame.kind {
        case .reject:
            let rejection = try? ExtensionJSON.decode(ExtensionRejection.self, from: frame.payload)
            throw ExtensionError.rejected(rejection?.code ?? .malformed, rejection?.message ?? "")
        case .welcome:
            guard frame.topic == ExtensionWelcome.topic, frame.sequence >= 1 else {
                throw ExtensionError.protocolViolation("The welcome frame is not valid.")
            }
            let welcome: ExtensionWelcome
            do {
                welcome = try ExtensionJSON.decode(ExtensionWelcome.self, from: frame.payload)
                try welcome.validate()
            } catch {
                throw ExtensionError.protocolViolation("The welcome is not valid.")
            }
            guard frame.session == welcome.session else {
                throw ExtensionError.protocolViolation("The welcome frame carried another session.")
            }
            guard ExtensionWire.supportedVersions.contains(welcome.wireVersion) else {
                throw ExtensionError.rejected(.unsupportedWireVersion, "")
            }
            return welcome
        default:
            throw ExtensionError.protocolViolation("Expected a welcome.")
        }
    }

    /// Queues a command. Never waits. Throws `.disconnected` once the
    /// connection has ended or is closing, `.overloaded` when the queue is full
    /// of messages that cannot be replaced (the connection is then closed).
    public func send(_ command: ExtensionCommand, replaceable: Bool = false) throws {
        try channel.enqueue(topic: command.topic, payload: command.payload, replaceable: replaceable)
    }

    /// Commands queued and not written yet. A sender that wants every message
    /// delivered can wait while this is near `ExtensionRuntime.outgoingQueueLimit`.
    public var queuedOutgoingCount: Int { channel.pendingOutgoingCount }

    /// Sends what is queued, then a goodbye, and closes.
    public func close(_ reason: ExtensionGoodbye.Reason) async {
        await channel.close(reason)
    }

    /// Waits for the connection to end.
    public var end: ExtensionConnectionEnd { get async { await channel.end } }

    /// The outcome, if the connection has already ended.
    public var currentEnd: ExtensionConnectionEnd? { channel.currentEnd }

    /// Call when an event on a known topic fails to decode or validate.
    public func reportSchemaFailure() { channel.reportSchemaFailure() }

    /// Decodes and validates a typed event. A failure is counted against the
    /// connection and returns `nil`.
    public func decode<P: ExtensionPayload>(_ event: ExtensionEvent, as type: P.Type) -> P? {
        do { return try event.decode(type) } catch {
            reportSchemaFailure()
            return nil
        }
    }
}
