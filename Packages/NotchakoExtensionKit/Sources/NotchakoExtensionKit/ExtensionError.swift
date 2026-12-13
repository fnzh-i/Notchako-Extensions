import Foundation

/// Everything that can go wrong between Notchako and a companion.
public enum ExtensionError: Error, Equatable, Sendable {
    /// Why a peer's code signature was not accepted.
    public enum TrustFailure: String, Equatable, Sendable, CaseIterable {
        /// The peer has no code signature.
        case unsigned
        /// The signature is broken, revoked, or does not chain to Apple.
        case invalidSignature
        /// Signed by a different Apple Developer team.
        case teamMismatch
        /// Its bundle identifier is not on the allow-list.
        case identifierNotAllowed
        /// This process has no team identity of its own, so it cannot name a team to trust.
        case hostUnsigned
        /// The peer's identity could not be read from the connection.
        case peerUnavailable
        /// Release builds only: the signature does not turn on the hardened runtime.
        case hardenedRuntimeMissing
        /// Release builds only: the signature has the `get-task-allow`
        /// entitlement, so any process of the user could attach to it.
        case debuggable
        /// The app on disk passed, but the process answering on its socket did
        /// not: something else is in the extension's place.
        case unexpectedPeer
    }

    public enum Operation: String, Equatable, Sendable, CaseIterable {
        case launch, connect, handshake, response
    }

    /// Why one side refused the handshake. Unknown values decode as `.unknown`.
    public enum RejectionCode: String, Codable, Sendable, CaseIterable {
        case unsupportedWireVersion, unsupportedAPIVersion, untrustedPeer, busy, malformed, unknown

        public init(from decoder: Decoder) throws {
            let text = try decoder.singleValueContainer().decode(String.self)
            self = RejectionCode(rawValue: text) ?? .unknown
        }
    }

    case notInstalled
    case invalidManifest(String)
    case untrusted(TrustFailure)
    case incompatible(ExtensionCompatibility.Reason)
    case launchFailed(String)
    case connectionFailed(String)
    case timeout(Operation)
    case rejected(RejectionCode, String)
    /// A malformed frame, a wrong session, a sequence that went backwards, or an unexpected message.
    case protocolViolation(String)
    case payloadTooLarge(Int)
    /// A known message whose body failed validation.
    case schema(topic: String, reason: String)
    case disconnected
    /// A bounded queue was full and the message could not be coalesced.
    case overloaded
    case permissionDenied(ExtensionPermission)
    case unavailable(String)

    /// Stable short code for logs and the troubleshooting line. Never contains user data.
    public var code: String {
        switch self {
        case .notInstalled: "notInstalled"
        case .invalidManifest: "invalidManifest"
        case .untrusted(let failure): "untrusted.\(failure.rawValue)"
        case .incompatible: "incompatible"
        case .launchFailed: "launchFailed"
        case .connectionFailed: "connectionFailed"
        case .timeout(let operation): "timeout.\(operation.rawValue)"
        case .rejected(let code, _): "rejected.\(code.rawValue)"
        case .protocolViolation: "protocolViolation"
        case .payloadTooLarge: "payloadTooLarge"
        case .schema: "schema"
        case .disconnected: "disconnected"
        case .overloaded: "overloaded"
        case .permissionDenied(let permission): "permissionDenied.\(permission.rawValue)"
        case .unavailable: "unavailable"
        }
    }
}

extension ExtensionError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .notInstalled:
            "The extension is not installed."
        case .invalidManifest(let reason):
            "The extension's manifest is not valid. \(reason)"
        case .untrusted(let failure):
            switch failure {
            case .unsigned: "The extension is not signed."
            case .invalidSignature: "The extension's signature is not valid."
            case .teamMismatch: "The extension was signed by a different developer."
            case .identifierNotAllowed: "This app is not an approved Notchako extension."
            case .hostUnsigned: "This build of Notchako is not signed, so it cannot verify extensions."
            case .peerUnavailable: "The extension's identity could not be verified."
            case .hardenedRuntimeMissing: "The extension was not signed with the hardened runtime."
            case .debuggable: "The extension was signed as a debug build."
            case .unexpectedPeer: "Another app answered in place of the extension."
            }
        case .incompatible:
            "The extension and this version of Notchako cannot work together."
        case .launchFailed(let reason):
            "The extension could not be started. \(reason)"
        case .connectionFailed(let reason):
            "Notchako could not connect to the extension. \(reason)"
        case .timeout(let operation):
            switch operation {
            case .launch: "The extension took too long to start."
            case .connect: "The extension did not accept a connection in time."
            case .handshake: "The extension did not finish connecting in time."
            case .response: "The extension did not answer in time."
            }
        case .rejected(_, let message):
            "The connection was refused. \(message)"
        case .protocolViolation(let reason):
            "The extension sent something unexpected. \(reason)"
        case .payloadTooLarge(let bytes):
            "A message of \(bytes) bytes is over the size limit."
        case .schema(let topic, let reason):
            "A \"\(topic)\" message was not valid. \(reason)"
        case .disconnected:
            "The extension disconnected."
        case .overloaded:
            "Messages are arriving faster than they can be handled."
        case .permissionDenied(let permission):
            "The extension does not have the \(permission.rawValue) permission."
        case .unavailable(let reason):
            reason
        }
    }
}
