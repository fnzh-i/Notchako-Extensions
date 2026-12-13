import Darwin
import Foundation
import NotchakoExtensionKit
@testable import NotchakoExtensionRuntime
import Security
import XCTest

final class TrustPolicyTests: XCTestCase {
    private let allowed: Set<String> = ["dev.fnsh.notchako", "dev.fnsh.notchako.direct"]

    private func identity(_ id: String? = "dev.fnsh.notchako", team: String? = testTeam,
                          signature: ExtensionCodeIdentity.Signature = .certificate, pinned: Bool = true,
                          user: uid_t? = geteuid(), hardened: Bool = true, debuggable: Bool = false) -> ExtensionCodeIdentity {
        ExtensionCodeIdentity(bundleIdentifier: id, teamIdentifier: team, signature: signature,
                              satisfiesPinnedRequirement: pinned, userID: user, hasHardenedRuntime: hardened,
                              allowsDebugging: debuggable)
    }

    private func release(_ candidate: ExtensionCodeIdentity, own: String? = testTeam) -> ExtensionError.TrustFailure? {
        ExtensionTrustPolicy.release.evaluate(candidate, ownTeamIdentifier: own, allowedIdentifiers: allowed)
    }

    func testReleasePolicyMatrix() {
        XCTAssertNil(release(identity()))
        XCTAssertNil(release(identity("dev.fnsh.notchako.direct")))
        XCTAssertEqual(release(identity(nil, team: nil, signature: .unsigned, pinned: false)), .unsigned)
        XCTAssertEqual(release(identity(signature: .adHoc, pinned: false)), .invalidSignature)
        XCTAssertEqual(release(identity(team: "ZZZZZ99999")), .teamMismatch)
        XCTAssertEqual(release(identity(team: nil)), .teamMismatch)
        XCTAssertEqual(release(identity("dev.fnsh.notchwho")), .identifierNotAllowed)
        XCTAssertEqual(release(identity(nil)), .identifierNotAllowed)
        XCTAssertEqual(release(identity(pinned: false)), .invalidSignature, "Claims alone are not enough.")
        XCTAssertEqual(release(identity(), own: nil), .hostUnsigned)
        XCTAssertEqual(release(identity(), own: "not-a-team"), .hostUnsigned)
    }

    func testReleasePolicyNeedsTheHardenedRuntimeAndNoDebugging() {
        XCTAssertEqual(release(identity(hardened: false)), .hardenedRuntimeMissing)
        XCTAssertEqual(release(identity(debuggable: true)), .debuggable)
        XCTAssertEqual(release(identity(hardened: false, debuggable: true)), .hardenedRuntimeMissing)
        // The other checks still come first.
        XCTAssertEqual(release(identity(team: "ZZZZZ99999", hardened: false)), .teamMismatch)
        XCTAssertEqual(release(identity(pinned: false, debuggable: true)), .invalidSignature)
        // The defaults describe a distribution build.
        let plain = ExtensionCodeIdentity(bundleIdentifier: "dev.fnsh.notchako", teamIdentifier: testTeam,
                                          signature: .certificate, satisfiesPinnedRequirement: true)
        XCTAssertTrue(plain.hasHardenedRuntime)
        XCTAssertFalse(plain.allowsDebugging)
        XCTAssertNil(release(plain))
    }

    func testReleaseValidatorRefusesADebuggablePeerAndBundle() throws {
        let debuggable = FakeInspector(own: FakeInspector.trusting.own,
                                       peer: { _, pin in
                                           var identity = FakeInspector.signed(pin)
                                           identity.allowsDebugging = true
                                           return identity
                                       },
                                       bundle: { _, pin in
                                           var identity = FakeInspector.signed(pin, userID: nil)
                                           identity.hasHardenedRuntime = false
                                           return identity
                                       })
        let validator = ExtensionSecurityValidator(policy: .release, inspector: debuggable, bundleVerdicts: nil)
        XCTAssertThrowsError(try validator.validateHost(.currentProcess)) { error in
            XCTAssertEqual(error as? ExtensionError, .untrusted(.debuggable))
        }
        XCTAssertThrowsError(try validator.validateBundle(at: URL(fileURLWithPath: "/nonexistent.app"),
                                                          allowedIdentifiers: ["dev.fnsh.test"])) { error in
            XCTAssertEqual(error as? ExtensionError, .untrusted(.hardenedRuntimeMissing))
        }
    }

    #if DEBUG
    func testDevelopmentPolicy() {
        let policy = ExtensionTrustPolicy.development()
        let unsigned = identity(nil, team: nil, signature: .unsigned, pinned: false)
        XCTAssertNil(policy.evaluate(unsigned, ownTeamIdentifier: nil, allowedIdentifiers: allowed))
        XCTAssertNil(policy.evaluate(identity(signature: .adHoc, pinned: false), ownTeamIdentifier: nil, allowedIdentifiers: allowed))
        XCTAssertEqual(policy.evaluate(identity("com.example.other", signature: .adHoc), ownTeamIdentifier: nil,
                                       allowedIdentifiers: allowed), .identifierNotAllowed)
        XCTAssertEqual(policy.evaluate(identity(user: geteuid() &+ 1), ownTeamIdentifier: nil, allowedIdentifiers: allowed),
                       .peerUnavailable)
        let widened = ExtensionTrustPolicy.development(additionalIdentifiers: ["extensionkit-probe"])
        XCTAssertNil(widened.evaluate(identity("extensionkit-probe", signature: .adHoc), ownTeamIdentifier: nil,
                                      allowedIdentifiers: allowed))
        // Debug builds of both sides are neither hardened nor locked against debugging.
        XCTAssertNil(policy.evaluate(identity(signature: .adHoc, pinned: false, hardened: false, debuggable: true),
                                     ownTeamIdentifier: nil, allowedIdentifiers: allowed))
    }
    #endif

    func testRequirementPinsIdentifierAndTeam() throws {
        let text = try XCTUnwrap(ExtensionCodeRequirement.text(identifier: "dev.fnsh.notchwho", team: testTeam))
        XCTAssertEqual(text, "anchor apple generic and identifier \"dev.fnsh.notchwho\" and ("
                       + "certificate leaf[field.1.2.840.113635.100.6.1.9] exists or ("
                       + "certificate 1[field.1.2.840.113635.100.6.2.6] exists and "
                       + "certificate leaf[field.1.2.840.113635.100.6.1.13] exists and "
                       + "certificate leaf[subject.OU] = \"ABCDE12345\") or ("
                       + "certificate 1[field.1.2.840.113635.100.6.2.1] exists and "
                       + "certificate leaf[subject.OU] = \"ABCDE12345\"))")
        XCTAssertNotNil(ExtensionCodeRequirement.compile(identifier: "dev.fnsh.notchwho", team: testTeam),
                        "Security.framework accepts the requirement.")
    }

    func testRequirementRefusesAnythingThatCouldBeInjected() {
        for identifier in ["dev.fnsh\" or anchor apple", "dev fnsh", "x", "dev..fnsh", "dev.fnsh/x", "dév.fnsh"] {
            XCTAssertNil(ExtensionCodeRequirement.text(identifier: identifier, team: testTeam), identifier)
        }
        for team in ["abcde12345", "ABCDE1234", "ABCDE123456", "ABCDE1234\"", "ABCDE 1234", ""] {
            XCTAssertNil(ExtensionCodeRequirement.text(identifier: "dev.fnsh.notchwho", team: team), team)
        }
    }

    func testReleaseValidatorWithoutOwnTeamRejectsWithoutLooking() {
        let asked = Box(0)
        let inspector = FakeInspector(own: nil, peer: { _, pin in asked.mutate { $0 += 1 }; return FakeInspector.signed(pin) },
                                      bundle: { _, pin in FakeInspector.signed(pin) })
        let validator = ExtensionSecurityValidator(policy: .release, inspector: inspector)
        XCTAssertNil(validator.ownTeamIdentifier)
        XCTAssertThrowsError(try validator.validateHost(.currentProcess)) { error in
            XCTAssertEqual(error as? ExtensionError, .untrusted(.hostUnsigned))
        }
        XCTAssertEqual(asked.value, 0)
    }

    func testValidatorPinsToItsOwnTeamAndTheAllowList() throws {
        let pins = Box<[ExtensionCodePin?]>([])
        let inspector = FakeInspector(own: FakeInspector.trusting.own,
                                      peer: { _, pin in pins.mutate { $0.append(pin) }; return FakeInspector.signed(pin) },
                                      bundle: { _, pin in FakeInspector.signed(pin) })
        let validator = ExtensionSecurityValidator(policy: .release, inspector: inspector)
        XCTAssertEqual(validator.ownTeamIdentifier, testTeam)
        try validator.validateHost(.currentProcess)
        try validator.validateCompanion(.currentProcess, descriptor: testDescriptor)
        XCTAssertEqual(pins.value, [ExtensionCodePin(team: testTeam, identifiers: NotchakoHost.bundleIdentifiers),
                                    ExtensionCodePin(team: testTeam, identifiers: [testDescriptor.bundleIdentifier])])
    }

    // MARK: Real Security.framework

    func testRealInspectorReadsThisProcess() throws {
        let own = try ExtensionSecurityInspector().identityOfCurrentProcess()
        XCTAssertNotNil(own.bundleIdentifier)
        XCTAssertEqual(own.userID, geteuid())
    }

    func testRealInspectorReadsTheHardenedRuntimeAndGetTaskAllow() throws {
        let codesign = URL(fileURLWithPath: "/usr/bin/codesign")
        // A plain executable: codesign puts no entitlements on a loadable bundle such as the test bundle.
        let executable = URL(fileURLWithPath: "/usr/bin/true")
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: codesign.path))
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: executable.path))
        let root = try shortTemporaryDirectory()
        defer { removeDirectory(root) }
        let entitlements = root.appendingPathComponent("debug.entitlements")
        try PropertyListSerialization.data(fromPropertyList: ["com.apple.security.get-task-allow": true],
                                           format: .xml, options: 0).write(to: entitlements)

        func signedCopy(_ name: String, _ arguments: [String]) throws -> ExtensionCodeIdentity {
            let app = try makeAppCopy(of: executable, in: root, name: name)
            let process = Process()
            process.executableURL = codesign
            process.arguments = ["--force", "--sign", "-"] + arguments + [app.path]
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try process.run()
            process.waitUntilExit()
            XCTAssertEqual(process.terminationStatus, 0, name)
            XCTAssertEqual(try ExtensionSecurityInspector().identity(ofBundleAt: app, pin: nil).signature, .adHoc)
            return try ExtensionSecurityInspector().identity(ofBundleAt: app, pin: nil)
        }

        let plain = try signedCopy("Plain", [])
        XCTAssertFalse(plain.hasHardenedRuntime)
        XCTAssertFalse(plain.allowsDebugging)
        let hardened = try signedCopy("Hardened", ["--options", "runtime"])
        XCTAssertTrue(hardened.hasHardenedRuntime)
        XCTAssertFalse(hardened.allowsDebugging)
        let debuggable = try signedCopy("Debuggable", ["--options", "runtime", "--entitlements", entitlements.path])
        XCTAssertTrue(debuggable.hasHardenedRuntime)
        XCTAssertTrue(debuggable.allowsDebugging)
    }

    /// A copy of `executable` in a fresh app bundle.
    private func makeAppCopy(of executable: URL, in root: URL, name: String) throws -> URL {
        let app = root.appendingPathComponent("\(name).app", isDirectory: true)
        let macOS = app.appendingPathComponent("Contents/MacOS", isDirectory: true)
        try FileManager.default.createDirectory(at: macOS, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: executable, to: macOS.appendingPathComponent(name))
        let info: [String: Any] = ["CFBundleIdentifier": "dev.fnsh.test", "CFBundleExecutable": name,
                                   "CFBundlePackageType": "APPL"]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: app.appendingPathComponent("Contents/Info.plist"))
        return app
    }

    func testReleasePolicyRejectsThisTestProcessAsAPeer() async throws {
        let directory = try shortTemporaryDirectory()
        defer { removeDirectory(directory) }
        let listener = try ExtensionSocketListener(directory: directory, socketName: "t")
        let accepted = Box<ExtensionSocketTransport?>(nil)
        listener.start { accepted.value = $0 }
        defer { listener.close() }
        let client = try ExtensionSocketTransport.connect(to: listener.path)
        defer { client.close() }
        await waitUntil { accepted.value != nil }

        let inspector = ExtensionSecurityInspector()
        let peer = try inspector.identity(ofPeer: client.peer, pin: nil)
        let own = try inspector.identityOfCurrentProcess()
        XCTAssertEqual(peer.bundleIdentifier, own.bundleIdentifier, "The peer is this very process.")
        XCTAssertEqual(peer.userID, geteuid())

        let validator = ExtensionSecurityValidator()
        XCTAssertThrowsError(try validator.validateHost(client.peer)) { error in
            guard case .untrusted = error as? ExtensionError else { return XCTFail("\(error)") }
        }
        XCTAssertThrowsError(try validator.validateCompanion(accepted.value!.peer, descriptor: testDescriptor))
        // A peer without an audit token cannot be named at all.
        XCTAssertThrowsError(try inspector.identity(ofPeer: .currentProcess, pin: nil)) { error in
            XCTAssertEqual(error as? ExtensionError, .untrusted(.peerUnavailable))
        }
    }

    func testReleasePolicyRejectsAnAdHocSignedBundle() throws {
        // The test bundle's own executable is ad-hoc signed by the linker. Copy it into a fresh app bundle.
        let executable = try XCTUnwrap(Bundle(for: Self.self).executableURL)
        let root = try shortTemporaryDirectory()
        defer { removeDirectory(root) }
        let app = root.appendingPathComponent("Probe.app", isDirectory: true)
        let macOS = app.appendingPathComponent("Contents/MacOS", isDirectory: true)
        try FileManager.default.createDirectory(at: macOS, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: executable, to: macOS.appendingPathComponent("Probe"))
        let info: [String: Any] = ["CFBundleIdentifier": "dev.fnsh.test", "CFBundleExecutable": "Probe",
                                   "CFBundlePackageType": "APPL"]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: app.appendingPathComponent("Contents/Info.plist"))

        let identity = try ExtensionSecurityInspector().identity(ofBundleAt: app,
                                                                 pin: ExtensionCodePin(team: testTeam, identifiers: ["dev.fnsh.test"]))
        XCTAssertNotEqual(identity.signature, .certificate)
        XCTAssertFalse(identity.satisfiesPinnedRequirement)
        XCTAssertNil(identity.teamIdentifier)

        XCTAssertThrowsError(try ExtensionSecurityValidator().validateBundle(at: app, allowedIdentifiers: ["dev.fnsh.test"])) { error in
            guard case .untrusted = error as? ExtensionError else { return XCTFail("\(error)") }
        }
        // Even claiming this process's team would not help: the real check runs on the signature.
        let claimingTeam = ExtensionSecurityValidator(policy: .release, inspector: OwnTeamClaim())
        XCTAssertThrowsError(try claimingTeam.validateBundle(at: app, allowedIdentifiers: ["dev.fnsh.test"])) { error in
            guard case .untrusted(let failure) = error as? ExtensionError else { return XCTFail("\(error)") }
            XCTAssertNotEqual(failure, .hostUnsigned)
        }
    }
}

/// The real inspector, except that this process pretends to have a team.
private struct OwnTeamClaim: ExtensionCodeInspecting {
    let real = ExtensionSecurityInspector()
    func identity(ofPeer peer: ExtensionPeerCredentials, pin: ExtensionCodePin?) throws -> ExtensionCodeIdentity {
        try real.identity(ofPeer: peer, pin: pin)
    }
    func identity(ofBundleAt url: URL, pin: ExtensionCodePin?) throws -> ExtensionCodeIdentity {
        try real.identity(ofBundleAt: url, pin: pin)
    }
    func identityOfCurrentProcess() throws -> ExtensionCodeIdentity {
        var own = try real.identityOfCurrentProcess()
        own.teamIdentifier = testTeam
        return own
    }
}
