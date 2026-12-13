import Darwin
import Foundation
import NotchakoExtensionKit
@testable import NotchakoExtensionRuntime
import XCTest

final class SocketSafetyTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws { directory = try shortTemporaryDirectory() }
    override func tearDown() { removeDirectory(directory) }

    private func mode(_ path: String) -> mode_t {
        var info = stat()
        XCTAssertEqual(lstat(path, &info), 0)
        return info.st_mode & 0o777
    }

    func testPathTooLongIsRefusedNotTruncated() throws {
        let deep = directory.appendingPathComponent(String(repeating: "d", count: 100), isDirectory: true)
        XCTAssertThrowsError(try ExtensionSocketListener(directory: deep, socketName: "t")) { error in
            guard case .pathTooLong = error as? ExtensionSocketError else { return XCTFail("\(error)") }
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: deep.path), "Nothing is created for a path that cannot work.")
        XCTAssertThrowsError(try ExtensionSocketTransport.connect(directory: deep, socketName: "t"))
        // 103 bytes fit, 104 do not.
        XCTAssertNoThrow(try ExtensionSocketAddress(String(repeating: "a", count: 103)))
        XCTAssertThrowsError(try ExtensionSocketAddress(String(repeating: "a", count: 104)))
        XCTAssertThrowsError(try ExtensionSocketAddress("a\u{0}b"))
    }

    func testFolderIsCreatedPrivateAndSocketIsOwnerOnly() throws {
        let folder = directory.appendingPathComponent("ipc", isDirectory: true)
        let listener = try ExtensionSocketListener(directory: folder, socketName: "t")
        defer { listener.close() }
        XCTAssertEqual(mode(folder.path), 0o700)
        XCTAssertEqual(mode(listener.path), 0o600)
        var info = stat()
        lstat(listener.path, &info)
        XCTAssertEqual(info.st_mode & S_IFMT, S_IFSOCK)
    }

    func testSymlinkedFolderIsRefused() throws {
        let real = directory.appendingPathComponent("real", isDirectory: true)
        try FileManager.default.createDirectory(at: real, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        let link = directory.appendingPathComponent("link", isDirectory: true)
        XCTAssertEqual(symlink(real.path, link.path), 0)
        XCTAssertThrowsError(try ExtensionSocketListener(directory: link, socketName: "t")) { error in
            XCTAssertEqual(error as? ExtensionSocketError, .unsafeDirectory("it is a symbolic link"))
        }
        XCTAssertThrowsError(try ExtensionSocketTransport.connect(directory: link, socketName: "t")) { error in
            XCTAssertEqual(error as? ExtensionSocketError, .unsafeDirectory("it is a symbolic link"))
        }
    }

    func testFolderWritableByOthersIsRefused() throws {
        for loose: mode_t in [0o770, 0o707, 0o777] {
            let folder = directory.appendingPathComponent("loose\(loose)", isDirectory: true)
            XCTAssertEqual(mkdir(folder.path, 0o700), 0)
            XCTAssertEqual(chmod(folder.path, loose), 0)
            XCTAssertThrowsError(try ExtensionSocketListener(directory: folder, socketName: "t")) { error in
                XCTAssertEqual(error as? ExtensionSocketError, .unsafeDirectory("others can write to it"))
            }
            XCTAssertThrowsError(try ExtensionSocketDirectory.check(folder))
        }
        // Readable by others is not a reason to refuse.
        let readable = directory.appendingPathComponent("readable", isDirectory: true)
        XCTAssertEqual(mkdir(readable.path, 0o755), 0)
        XCTAssertEqual(chmod(readable.path, 0o755), 0)
        XCTAssertNoThrow(try ExtensionSocketDirectory.check(readable))
    }

    func testFileInsteadOfFolderIsRefused() throws {
        let file = directory.appendingPathComponent("file")
        XCTAssertTrue(FileManager.default.createFile(atPath: file.path, contents: Data()))
        XCTAssertThrowsError(try ExtensionSocketDirectory.check(file)) { error in
            XCTAssertEqual(error as? ExtensionSocketError, .unsafeDirectory("it is not a folder"))
        }
    }

    func testStaleSocketFileIsReplaced() throws {
        // A copy that crashed leaves a bound socket file nobody listens on.
        let path = try ExtensionSocketDirectory.socketPath(in: directory, socketName: "t")
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        let address = try ExtensionSocketAddress(path)
        XCTAssertEqual(address.withSockaddr { Darwin.bind(fd, $0, $1) }, 0)
        close(fd)
        XCTAssertTrue(FileManager.default.fileExists(atPath: path))
        XCTAssertThrowsError(try ExtensionSocketTransport.connect(to: path)) { error in
            XCTAssertEqual(error as? ExtensionSocketError, .nothingListening)
        }

        let listener = try ExtensionSocketListener(directory: directory, socketName: "t")
        listener.start { $0.close() }
        XCTAssertNoThrow(try ExtensionSocketTransport.connect(to: path).close())
        listener.close()
        XCTAssertFalse(FileManager.default.fileExists(atPath: path))
    }

    func testLiveSocketFileMeansAnotherInstance() throws {
        let first = try ExtensionSocketListener(directory: directory, socketName: "t")
        first.start { $0.close() }
        defer { first.close() }
        XCTAssertThrowsError(try ExtensionSocketListener(directory: directory, socketName: "t")) { error in
            XCTAssertEqual(error as? ExtensionSocketError, .alreadyListening)
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: first.path), "The live socket was left alone.")
    }

    func testSomethingElseAtTheSocketPathIsLeftAlone() throws {
        let path = try ExtensionSocketDirectory.socketPath(in: directory, socketName: "t")
        XCTAssertTrue(FileManager.default.createFile(atPath: path, contents: Data("keep".utf8)))
        XCTAssertThrowsError(try ExtensionSocketListener(directory: directory, socketName: "t")) { error in
            XCTAssertEqual(error as? ExtensionSocketError, .pathOccupied("it is not a socket"))
        }
        XCTAssertEqual(FileManager.default.contents(atPath: path), Data("keep".utf8))
    }

    func testClosingAListenerDoesNotRemoveASuccessorsSocket() throws {
        let first = try ExtensionSocketListener(directory: directory, socketName: "t")
        unlink(first.path)
        // Something that ignores the lock binds the path while the first copy still runs.
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        defer { close(fd) }
        XCTAssertEqual(try ExtensionSocketAddress(first.path).withSockaddr { Darwin.bind(fd, $0, $1) }, 0)
        first.close()
        XCTAssertTrue(FileManager.default.fileExists(atPath: first.path))
        unlink(first.path)
    }

    func testConnectingWithNothingThereSaysSo() {
        XCTAssertThrowsError(try ExtensionSocketTransport.connect(directory: directory, socketName: "t")) { error in
            XCTAssertEqual(error as? ExtensionSocketError, .nothingListening)
        }
    }

    func testDirectoryResolution() throws {
        let container = directory.appendingPathComponent("group", isDirectory: true)
        let asked = Box<String?>(nil)
        let resolved = try ExtensionSocketDirectory.resolve(teamIdentifier: testTeam) { group in
            asked.value = group
            return container
        }
        XCTAssertEqual(asked.value, "ABCDE12345.dev.fnsh.notchako")
        XCTAssertEqual(resolved, container.appendingPathComponent("ipc", isDirectory: true))

        XCTAssertThrowsError(try ExtensionSocketDirectory.resolve(teamIdentifier: testTeam) { _ in nil })

        #if DEBUG
        // Debug builds without a team use a private folder in the user's caches.
        let fallback = try ExtensionSocketDirectory.resolve(teamIdentifier: nil) { _ in XCTFail("No team, no group"); return nil }
        XCTAssertTrue(fallback.path.hasSuffix("Library/Caches/dev.fnsh.notchako.extensions-dev/ipc"))
        // And the override wins when set.
        setenv("NOTCHAKO_EXTENSION_IPC_DIR", directory.path, 1)
        defer { unsetenv("NOTCHAKO_EXTENSION_IPC_DIR") }
        XCTAssertEqual(try ExtensionSocketDirectory.resolve(teamIdentifier: testTeam) { _ in nil }.path, directory.path)
        #else
        XCTAssertThrowsError(try ExtensionSocketDirectory.resolve(teamIdentifier: nil))
        #endif
    }

    func testBothDescriptorSocketNamesFitInAnAppGroupPath() throws {
        // This user's real App Group container path, plus room for a longer user name, still fits.
        let container = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(String(repeating: "u", count: 12), isDirectory: true)
            .appendingPathComponent("Library/Group Containers/ABCDE12345.dev.fnsh.notchako/ipc", isDirectory: true)
        XCTAssertNoThrow(try ExtensionSocketDirectory.socketPath(in: container, socketName: "nw"))
        XCTAssertNoThrow(try ExtensionSocketDirectory.socketPath(in: container, socketName: "la"))
    }
}
