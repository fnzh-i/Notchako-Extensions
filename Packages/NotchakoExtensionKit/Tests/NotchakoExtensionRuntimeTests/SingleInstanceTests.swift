import Darwin
import Foundation
import NotchakoExtensionKit
@testable import NotchakoExtensionRuntime
import XCTest

final class SingleInstanceTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws { directory = try shortTemporaryDirectory() }
    override func tearDown() { removeDirectory(directory) }

    /// Several copies start at the same moment. Exactly one may end up
    /// listening, and its socket file must still be there afterwards.
    func testListenersRacingInOneProcessLeaveExactlyOneOwner() throws {
        let contenders = 8
        for round in 0..<40 {
            let folder = directory.appendingPathComponent("r\(round)", isDirectory: true)
            let winners = Box<[ExtensionSocketListener]>([])
            let others = Box<[String]>([])
            let accepted = Box<[ExtensionSocketTransport]>([])
            DispatchQueue.concurrentPerform(iterations: contenders) { _ in
                do {
                    let listener = try ExtensionSocketListener(directory: folder, socketName: "t")
                    // Accept promptly, but hold the peer until the probe has finished
                    // obtaining credentials. Closing it immediately races the client's
                    // socket configuration on macOS 15; this test is about listener ownership.
                    listener.start { transport in accepted.mutate { $0.append(transport) } }
                    winners.mutate { $0.append(listener) }
                } catch {
                    others.mutate { $0.append("\(error)") }
                }
            }
            defer {
                winners.value.forEach { $0.close() }
                accepted.value.forEach { $0.close() }
            }
            XCTAssertEqual(winners.value.count, 1, "round \(round): \(others.value)")
            XCTAssertEqual(Set(others.value), contenders > 1 ? ["\(ExtensionSocketError.alreadyListening)"] : [],
                           "round \(round)")
            guard let winner = winners.value.first else { continue }
            XCTAssertTrue(FileManager.default.fileExists(atPath: winner.path), "round \(round)")
            XCTAssertNoThrow(try ExtensionSocketTransport.connect(to: winner.path).close(), "round \(round)")
        }
    }

    func testTheLockIsReleasedOnClose() throws {
        let first = try ExtensionSocketListener(directory: directory, socketName: "t")
        first.start { $0.close() }
        XCTAssertThrowsError(try ExtensionSocketListener(directory: directory, socketName: "t")) { error in
            XCTAssertEqual(error as? ExtensionSocketError, .alreadyListening)
        }
        first.close()
        let second = try ExtensionSocketListener(directory: directory, socketName: "t")
        second.close()
    }

    func testAListenerThatHoldsTheLockButIsGoneIsNotWaitedOnForever() throws {
        // A copy that crashed released its lock with its process; a lock file
        // left behind on its own is not a reason to refuse.
        let lock = directory.appendingPathComponent("t.lock")
        XCTAssertTrue(FileManager.default.createFile(atPath: lock.path, contents: Data()))
        let listener = try ExtensionSocketListener(directory: directory, socketName: "t")
        listener.close()
    }

    func testLockFileIsOwnerOnlyAndNotFollowedThroughALink() throws {
        let listener = try ExtensionSocketListener(directory: directory, socketName: "t")
        var info = stat()
        XCTAssertEqual(lstat(directory.appendingPathComponent("t.lock").path, &info), 0)
        XCTAssertEqual(info.st_mode & 0o777, 0o600)
        listener.close()

        let other = directory.appendingPathComponent("elsewhere")
        XCTAssertTrue(FileManager.default.createFile(atPath: other.path, contents: Data()))
        XCTAssertEqual(symlink(other.path, directory.appendingPathComponent("u.lock").path), 0)
        XCTAssertThrowsError(try ExtensionSocketListener(directory: directory, socketName: "u")) { error in
            guard case .pathOccupied = error as? ExtensionSocketError else { return XCTFail("\(error)") }
        }
    }

    // MARK: Someone else on the socket

    /// A process that is not a trusted copy listens on the companion's socket.
    func testAnUntrustedListenerIsReportedNotTakenForAnotherCopy() throws {
        let squatter = try ExtensionSocketListener(directory: directory, socketName: "t")
        squatter.start { $0.close() }
        defer { squatter.close() }
        XCTAssertThrowsError(try ExtensionSocketListener(directory: directory, socketName: "t",
                                                         isTrustedOccupant: { _ in false })) { error in
            XCTAssertEqual(error as? ExtensionSocketError, .socketOccupiedByUntrustedProcess)
        }
        XCTAssertThrowsError(try ExtensionSocketListener(directory: directory, socketName: "t",
                                                         isTrustedOccupant: { _ in true })) { error in
            XCTAssertEqual(error as? ExtensionSocketError, .alreadyListening)
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: squatter.path), "The occupant's socket was left alone.")
    }

    func testTheServerChecksWhoIsOnItsSocket() throws {
        let squatter = try ExtensionSocketListener(directory: directory, socketName: testDescriptor.socketName)
        squatter.start { $0.close() }
        defer { squatter.close() }

        let untrusting = makeServer(directory: directory,
                                    validator: ExtensionSecurityValidator(policy: .release, inspector: FakeInspector.unsignedPeers))
        XCTAssertThrowsError(try untrusting.start()) { error in
            XCTAssertEqual(error as? ExtensionSocketError, .socketOccupiedByUntrustedProcess)
        }
        let trusting = makeServer(directory: directory)
        XCTAssertThrowsError(try trusting.start()) { error in
            XCTAssertEqual(error as? ExtensionSocketError, .alreadyListening)
        }
    }

    func testTheServerAsksForItsOwnIdentifier() throws {
        let squatter = try ExtensionSocketListener(directory: directory, socketName: testDescriptor.socketName)
        squatter.start { $0.close() }
        defer { squatter.close() }
        let asked = Box<[Set<String>]>([])
        let inspector = FakeInspector(
            own: ExtensionCodeIdentity(bundleIdentifier: "dev.fnsh.test", teamIdentifier: testTeam, signature: .certificate,
                                       satisfiesPinnedRequirement: false),
            peer: { _, pin in asked.mutate { $0.append(pin?.identifiers ?? []) }; return FakeInspector.signed(pin) },
            bundle: { _, pin in FakeInspector.signed(pin) })
        let server = makeServer(directory: directory, validator: ExtensionSecurityValidator(policy: .release, inspector: inspector))
        XCTAssertThrowsError(try server.start())
        XCTAssertEqual(asked.value, [["dev.fnsh.test"]])
    }

    func testUntrustedOccupantMapsToAVisibleError() {
        XCTAssertEqual(ExtensionSocketError.socketOccupiedByUntrustedProcess.asExtensionError,
                       .unavailable("Another app is using this extension's socket."))
        XCTAssertNotNil(ExtensionSocketError.socketOccupiedByUntrustedProcess.errorDescription)
    }
}
