import Darwin
import Foundation
import NotchakoExtensionKit
import Security

/// What a code signature says about one piece of code. Produced by an
/// `ExtensionCodeInspecting`; judged by an `ExtensionTrustPolicy`.
public struct ExtensionCodeIdentity: Equatable, Sendable {
    public enum Signature: String, Equatable, Sendable {
        /// No code signature at all.
        case unsigned
        /// Signed without a certificate ("-"), as the linker and local builds do.
        case adHoc
        /// Signed with a certificate.
        case certificate
    }

    /// The signing identifier; for an app it is its bundle identifier.
    public var bundleIdentifier: String?
    public var teamIdentifier: String?
    public var signature: Signature
    /// The signature validated against a requirement that pins the Apple
    /// anchor, this identifier and the team. False when no check was asked for.
    public var satisfiesPinnedRequirement: Bool
    /// The process owner, for a running peer. `nil` for code on disk.
    public var userID: uid_t?
    /// The signature turns on the hardened runtime (`codesign --options runtime`).
    public var hasHardenedRuntime: Bool
    /// The signature carries `com.apple.security.get-task-allow`, as debug
    /// builds do: another process of the user may attach to it and change it.
    public var allowsDebugging: Bool

    /// `ExtensionSecurityInspector` always reads the last two from the
    /// signature. Their defaults describe a distribution build, so identities
    /// made by hand (fakes in tests) keep meaning what they did before.
    public init(bundleIdentifier: String?, teamIdentifier: String?, signature: Signature,
                satisfiesPinnedRequirement: Bool, userID: uid_t? = nil,
                hasHardenedRuntime: Bool = true, allowsDebugging: Bool = false) {
        self.bundleIdentifier = bundleIdentifier
        self.teamIdentifier = teamIdentifier
        self.signature = signature
        self.satisfiesPinnedRequirement = satisfiesPinnedRequirement
        self.userID = userID
        self.hasHardenedRuntime = hasHardenedRuntime
        self.allowsDebugging = allowsDebugging
    }
}

/// The team and identifiers a signature must be pinned to.
public struct ExtensionCodePin: Equatable, Sendable {
    public var team: String
    public var identifiers: Set<String>

    public init(team: String, identifiers: Set<String>) {
        self.team = team
        self.identifiers = identifiers
    }
}

/// Reads code identities. The real one asks Security.framework; tests use fakes.
public protocol ExtensionCodeInspecting: Sendable {
    /// The code running on the other end of a connection. When `pin` is given
    /// and the peer's identifier is one of `pin.identifiers`, its signature is
    /// checked against the pinned requirement for that identifier and team.
    /// Throws `ExtensionError.untrusted(.peerUnavailable)` when the peer cannot be named.
    func identity(ofPeer peer: ExtensionPeerCredentials, pin: ExtensionCodePin?) throws -> ExtensionCodeIdentity
    /// An app bundle on disk: every architecture and all nested code are checked.
    func identity(ofBundleAt url: URL, pin: ExtensionCodePin?) throws -> ExtensionCodeIdentity
    /// This process.
    func identityOfCurrentProcess() throws -> ExtensionCodeIdentity
}

// MARK: - Requirement

/// Builds the code requirement the release policy checks. Team and identifier
/// always come from this process and the host's allow-list, never from a manifest.
public enum ExtensionCodeRequirement {
    /// Apple Team IDs: exactly ten upper-case letters or digits.
    public static func isTeamIdentifier(_ text: String) -> Bool {
        text.utf8.count == 10 && text.utf8.allSatisfy { ($0 >= 0x30 && $0 <= 0x39) || ($0 >= 0x41 && $0 <= 0x5A) }
    }

    /// Reverse-DNS identifiers only: letters, digits, "-" and ".". No quotes,
    /// spaces or anything else that could change the meaning of the requirement.
    public static func isCodeIdentifier(_ text: String) -> Bool {
        ExtensionIdentifier(text).isWellFormed
    }

    /// The requirement text, or `nil` when either value fails the character checks.
    ///
    /// The three alternatives are a Mac App Store signature, a Developer ID
    /// signature of the team, and an Apple development or distribution
    /// certificate of the team.
    public static func text(identifier: String, team: String) -> String? {
        guard isCodeIdentifier(identifier), isTeamIdentifier(team) else { return nil }
        return "anchor apple generic and identifier \"\(identifier)\" and ("
            + "certificate leaf[field.1.2.840.113635.100.6.1.9] exists or ("
            + "certificate 1[field.1.2.840.113635.100.6.2.6] exists and "
            + "certificate leaf[field.1.2.840.113635.100.6.1.13] exists and "
            + "certificate leaf[subject.OU] = \"\(team)\") or ("
            + "certificate 1[field.1.2.840.113635.100.6.2.1] exists and "
            + "certificate leaf[subject.OU] = \"\(team)\"))"
    }

    static func compile(identifier: String, team: String) -> SecRequirement? {
        guard let text = text(identifier: identifier, team: team) else { return nil }
        var requirement: SecRequirement?
        guard SecRequirementCreateWithString(text as CFString, [], &requirement) == errSecSuccess else { return nil }
        return requirement
    }
}

// MARK: - Policy

/// Who may be on the other end. Release builds have exactly one policy.
public enum ExtensionTrustPolicy: Equatable, Sendable {
    /// Same team as this process, an allowed identifier, and a signature that
    /// chains to Apple and pins both, with the hardened runtime on and no
    /// `get-task-allow`. A process without a team trusts no one.
    case release
    #if DEBUG
    /// Debug builds only: same user, an allowed identifier when the peer has
    /// one, no signature needed. `additionalIdentifiers` widens the allow-list
    /// for local tools.
    case development(additionalIdentifiers: Set<String> = [])
    #endif

    /// `nil` when the identity is trusted, otherwise the first reason it is not.
    public func evaluate(_ identity: ExtensionCodeIdentity, ownTeamIdentifier: String?,
                         allowedIdentifiers: Set<String>, ownUserID: uid_t = geteuid()) -> ExtensionError.TrustFailure? {
        switch self {
        case .release:
            return Self.evaluateRelease(identity, ownTeamIdentifier: ownTeamIdentifier, allowedIdentifiers: allowedIdentifiers)
        #if DEBUG
        case .development(let additional):
            return Self.evaluateDevelopment(identity, allowedIdentifiers: allowedIdentifiers.union(additional),
                                            ownUserID: ownUserID)
        #endif
        }
    }

    private static func evaluateRelease(_ identity: ExtensionCodeIdentity, ownTeamIdentifier: String?,
                                        allowedIdentifiers: Set<String>) -> ExtensionError.TrustFailure? {
        guard let ownTeamIdentifier, ExtensionCodeRequirement.isTeamIdentifier(ownTeamIdentifier) else { return .hostUnsigned }
        switch identity.signature {
        case .unsigned: return .unsigned
        case .adHoc: return .invalidSignature
        case .certificate: break
        }
        guard let identifier = identity.bundleIdentifier, allowedIdentifiers.contains(identifier) else {
            return .identifierNotAllowed
        }
        guard identity.teamIdentifier == ownTeamIdentifier else { return .teamMismatch }
        guard identity.satisfiesPinnedRequirement else { return .invalidSignature }
        // Without these another process of the same user could inject code into
        // the peer or attach to it, and speak with its signature.
        guard identity.hasHardenedRuntime else { return .hardenedRuntimeMissing }
        guard !identity.allowsDebugging else { return .debuggable }
        return nil
    }

    #if DEBUG
    private static func evaluateDevelopment(_ identity: ExtensionCodeIdentity, allowedIdentifiers: Set<String>,
                                            ownUserID: uid_t) -> ExtensionError.TrustFailure? {
        if let userID = identity.userID, userID != ownUserID { return .peerUnavailable }
        if let identifier = identity.bundleIdentifier, !allowedIdentifiers.contains(identifier) {
            return .identifierNotAllowed
        }
        return nil
    }
    #endif
}

// MARK: - Validator

/// Decides whether a peer or an app on disk may be talked to. The host checks
/// against the descriptor's bundle identifier; a companion checks against
/// `NotchakoHost.bundleIdentifiers`.
public struct ExtensionSecurityValidator: Sendable {
    public let policy: ExtensionTrustPolicy
    public let inspector: any ExtensionCodeInspecting
    /// This process's own team, read once from its code signature.
    public let ownTeamIdentifier: String?
    /// Bundles that already passed `validateBundle` and have not changed on
    /// disk since. Shared by copies of this validator; `nil` checks every time.
    public let bundleVerdicts: ExtensionBundleVerdictCache?

    public init(policy: ExtensionTrustPolicy = .release,
                inspector: any ExtensionCodeInspecting = ExtensionSecurityInspector(),
                bundleVerdicts: ExtensionBundleVerdictCache? = ExtensionBundleVerdictCache()) {
        self.policy = policy
        self.inspector = inspector
        self.bundleVerdicts = bundleVerdicts
        let team = (try? inspector.identityOfCurrentProcess())?.teamIdentifier
        ownTeamIdentifier = team.flatMap { ExtensionCodeRequirement.isTeamIdentifier($0) ? $0 : nil }
    }

    /// Throws `ExtensionError.untrusted` unless the connected peer is trusted.
    @discardableResult
    public func validatePeer(_ peer: ExtensionPeerCredentials, allowedIdentifiers: Set<String>) throws -> ExtensionCodeIdentity {
        try validate(allowedIdentifiers: allowedIdentifiers) { pin in try inspector.identity(ofPeer: peer, pin: pin) }
    }

    /// Throws `ExtensionError.untrusted` unless the app at `url` is trusted.
    ///
    /// The full check reads and hashes the whole app, so a passed verdict is
    /// kept in `bundleVerdicts` until the app's fingerprint on disk changes.
    /// The fingerprint is taken before the check and again after it; the
    /// verdict is kept only when both match.
    @discardableResult
    public func validateBundle(at url: URL, allowedIdentifiers: Set<String>) throws -> ExtensionCodeIdentity {
        let check = { try validate(allowedIdentifiers: allowedIdentifiers) { pin in try inspector.identity(ofBundleAt: url, pin: pin) } }
        guard let cache = bundleVerdicts, let before = ExtensionBundleFingerprint(bundleAt: url) else { return try check() }
        let path = url.standardizedFileURL.path
        let pin = ownTeamIdentifier.map { ExtensionCodePin(team: $0, identifiers: allowedIdentifiers) }
        if let identity = cache.identity(forBundleAt: path, fingerprint: before, allowedIdentifiers: allowedIdentifiers, pin: pin),
           policy.evaluate(identity, ownTeamIdentifier: ownTeamIdentifier, allowedIdentifiers: allowedIdentifiers) == nil {
            return identity
        }
        let identity: ExtensionCodeIdentity
        do {
            identity = try check()
        } catch {
            cache.remove(bundleAt: path)
            throw error
        }
        if ExtensionBundleFingerprint(bundleAt: url) == before {
            cache.store(identity, forBundleAt: path, fingerprint: before, allowedIdentifiers: allowedIdentifiers, pin: pin)
        }
        return identity
    }

    /// For a companion: the peer must be Notchako.
    @discardableResult
    public func validateHost(_ peer: ExtensionPeerCredentials) throws -> ExtensionCodeIdentity {
        try validatePeer(peer, allowedIdentifiers: NotchakoHost.bundleIdentifiers)
    }

    /// For the host: the peer must be the descriptor's companion.
    @discardableResult
    public func validateCompanion(_ peer: ExtensionPeerCredentials, descriptor: ExtensionDescriptor) throws -> ExtensionCodeIdentity {
        try validatePeer(peer, allowedIdentifiers: [descriptor.bundleIdentifier])
    }

    private func validate(allowedIdentifiers: Set<String>,
                          inspect: (ExtensionCodePin?) throws -> ExtensionCodeIdentity) throws -> ExtensionCodeIdentity {
        if policy == .release, ownTeamIdentifier == nil { throw ExtensionError.untrusted(.hostUnsigned) }
        let pin = ownTeamIdentifier.map { ExtensionCodePin(team: $0, identifiers: allowedIdentifiers) }
        let identity: ExtensionCodeIdentity
        do {
            identity = try inspect(pin)
        } catch let error as ExtensionError {
            throw error
        } catch {
            throw ExtensionError.untrusted(.peerUnavailable)
        }
        if let failure = policy.evaluate(identity, ownTeamIdentifier: ownTeamIdentifier, allowedIdentifiers: allowedIdentifiers) {
            throw ExtensionError.untrusted(failure)
        }
        return identity
    }
}

// MARK: - Security.framework

/// The real inspector.
public struct ExtensionSecurityInspector: ExtensionCodeInspecting {
    public init() {}

    public func identity(ofPeer peer: ExtensionPeerCredentials, pin: ExtensionCodePin?) throws -> ExtensionCodeIdentity {
        guard let token = peer.auditToken, token.count == MemoryLayout<audit_token_t>.size else {
            throw ExtensionError.untrusted(.peerUnavailable)
        }
        var code: SecCode?
        let attributes = [kSecGuestAttributeAudit: token as CFData] as CFDictionary
        guard SecCodeCopyGuestWithAttributes(nil, attributes, [], &code) == errSecSuccess, let code else {
            throw ExtensionError.untrusted(.peerUnavailable)
        }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode else {
            throw ExtensionError.untrusted(.peerUnavailable)
        }
        var identity = Self.signingIdentity(of: staticCode)
        identity.userID = peer.userID
        if let requirement = Self.pinnedRequirement(for: identity, pin: pin) {
            identity.satisfiesPinnedRequirement = SecCodeCheckValidity(code, [], requirement) == errSecSuccess
        }
        return identity
    }

    public func identity(ofBundleAt url: URL, pin: ExtensionCodePin?) throws -> ExtensionCodeIdentity {
        var staticCode: SecStaticCode?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &staticCode) == errSecSuccess, let staticCode else {
            throw ExtensionError.untrusted(.unsigned)
        }
        var identity = Self.signingIdentity(of: staticCode)
        if let requirement = Self.pinnedRequirement(for: identity, pin: pin) {
            let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSCheckNestedCode | kSecCSStrictValidate)
            identity.satisfiesPinnedRequirement = SecStaticCodeCheckValidity(staticCode, flags, requirement) == errSecSuccess
        }
        return identity
    }

    public func identityOfCurrentProcess() throws -> ExtensionCodeIdentity {
        var code: SecCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code else { throw ExtensionError.untrusted(.peerUnavailable) }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode else {
            throw ExtensionError.untrusted(.peerUnavailable)
        }
        var identity = Self.signingIdentity(of: staticCode)
        identity.userID = geteuid()
        return identity
    }

    private static func pinnedRequirement(for identity: ExtensionCodeIdentity, pin: ExtensionCodePin?) -> SecRequirement? {
        guard let pin, let identifier = identity.bundleIdentifier, pin.identifiers.contains(identifier) else { return nil }
        return ExtensionCodeRequirement.compile(identifier: identifier, team: pin.team)
    }

    private static let getTaskAllow = "com.apple.security.get-task-allow"

    /// Reads what the signature claims, without trusting it yet.
    private static func signingIdentity(of code: SecStaticCode) -> ExtensionCodeIdentity {
        var information: CFDictionary?
        // Requirement information brings the entitlements along.
        let flags = SecCSFlags(rawValue: kSecCSSigningInformation | kSecCSRequirementInformation)
        let status = SecCodeCopySigningInformation(code, flags, &information)
        guard status == errSecSuccess, let dictionary = information as? [String: Any],
              let identifier = dictionary[kSecCodeInfoIdentifier as String] as? String else {
            return ExtensionCodeIdentity(bundleIdentifier: nil, teamIdentifier: nil, signature: .unsigned,
                                         satisfiesPinnedRequirement: false)
        }
        let codeFlags = (dictionary[kSecCodeInfoFlags as String] as? NSNumber)?.uint32Value ?? 0
        let adHoc = codeFlags & SecCodeSignatureFlags.adhoc.rawValue != 0
        let entitlements = dictionary[kSecCodeInfoEntitlementsDict as String] as? [String: Any]
        let debuggable = (entitlements?[getTaskAllow] as? Bool) ?? (entitlements?[getTaskAllow] as? NSNumber)?.boolValue ?? false
        return ExtensionCodeIdentity(bundleIdentifier: identifier,
                                     teamIdentifier: dictionary[kSecCodeInfoTeamIdentifier as String] as? String,
                                     signature: adHoc ? .adHoc : .certificate,
                                     satisfiesPinnedRequirement: false,
                                     hasHardenedRuntime: codeFlags & SecCodeSignatureFlags.runtime.rawValue != 0,
                                     allowsDebugging: debuggable)
    }
}
