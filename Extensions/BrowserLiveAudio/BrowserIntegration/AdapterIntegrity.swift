import Foundation
import Security

/// What the app's own signature check found, before the adapter helper runs.
public enum AdapterIntegrity: Equatable, Sendable {
    /// The app, its nested framework and its resources are as they were signed.
    case valid
    /// Debug builds only: the app has no bundle signature to check (a plain
    /// `swift build`, or a bundle signed by the linker only).
    case unsignedDevelopmentBuild
    /// The app is unsigned, or something in it changed after signing.
    case invalid(OSStatus)
}

/// Checks the app before the adapter helper starts. The helper runs inside
/// /usr/bin/perl, which loads the adapter script and framework from the app,
/// so a changed script or framework would run with this app's permissions.
/// Tests pass fakes.
public protocol AdapterIntegrityChecking: Sendable {
    func check() -> AdapterIntegrity
}

/// The real check: the app's static signature, nested code included, with
/// strict validation.
public struct BundleSignatureCheck: AdapterIntegrityChecking {
    public static let flags = SecCSFlags(rawValue: kSecCSCheckNestedCode | kSecCSStrictValidate | kSecCSCheckAllArchitectures)

    public let bundleURL: URL

    public init(bundleURL: URL = Bundle.main.bundleURL) {
        self.bundleURL = bundleURL
    }

    public func check() -> AdapterIntegrity {
        #if DEBUG
        Self.verdict(for: Self.validate(bundleURL), allowsUnsigned: true)
        #else
        Self.verdict(for: Self.validate(bundleURL), allowsUnsigned: false)
        #endif
    }

    /// The status of `SecStaticCodeCheckValidity` for the bundle.
    public static func validate(_ bundleURL: URL) -> OSStatus {
        var code: SecStaticCode?
        let created = SecStaticCodeCreateWithPath(bundleURL as CFURL, [], &code)
        guard created == errSecSuccess, let code else { return created }
        return SecStaticCodeCheckValidity(code, flags, nil)
    }

    /// Statuses that mean "never signed as a bundle", as opposed to "signed and
    /// then changed". Only debug builds accept them.
    static let unsignedStatuses: Set<OSStatus> = [
        errSecCSUnsigned, errSecCSResourcesNotFound, errSecCSResourcesNotSealed, errSecCSBadBundleFormat,
    ]

    static func verdict(for status: OSStatus, allowsUnsigned: Bool) -> AdapterIntegrity {
        if status == errSecSuccess { return .valid }
        if allowsUnsigned, unsignedStatuses.contains(status) { return .unsignedDevelopmentBuild }
        return .invalid(status)
    }
}
