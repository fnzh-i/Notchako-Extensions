import Darwin
import Dispatch
import Foundation
import NotchakoExtensionKit

/// Why a socket could not be opened. Raised while setting up, before any
/// message is exchanged; the connection layer turns it into an `ExtensionError`.
public enum ExtensionSocketError: Error, Equatable, Sendable {
    /// The path does not fit `sun_path` (104 bytes including the terminator).
    case pathTooLong(bytes: Int)
    /// The socket folder is a symbolic link, not a folder, owned by someone
    /// else, or writable by others.
    case unsafeDirectory(String)
    /// Something that is not our socket is in the way.
    case pathOccupied(String)
    /// Another copy is already listening on this socket.
    case alreadyListening
    /// A process that failed the listener's trust check is listening on this
    /// socket. The companion should say so rather than quit as if it were
    /// another copy of itself.
    case socketOccupiedByUntrustedProcess
    /// No socket file, or nothing accepting on it.
    case nothingListening
    case system(call: String, code: Int32)

    var asExtensionError: ExtensionError {
        switch self {
        case .nothingListening: .connectionFailed("The extension is not running.")
        case .alreadyListening: .unavailable("Another copy of the extension is already running.")
        case .socketOccupiedByUntrustedProcess: .unavailable("Another app is using this extension's socket.")
        default: .connectionFailed(localizedDescription)
        }
    }
}

extension ExtensionSocketError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .pathTooLong(let bytes): "The socket path is \(bytes) bytes; at most 103 fit."
        case .unsafeDirectory(let reason): "The socket folder is not safe to use: \(reason)."
        case .pathOccupied(let reason): "The socket path is in use: \(reason)."
        case .alreadyListening: "Another copy is already listening on this socket."
        case .socketOccupiedByUntrustedProcess: "An app that is not a trusted copy is listening on this socket."
        case .nothingListening: "Nothing is listening on this socket."
        case .system(let call, let code): "\(call) failed: \(String(cString: strerror(code)))."
        }
    }
}

// MARK: - Folder

/// Where the companions' sockets live, and the checks both sides run on it.
public enum ExtensionSocketDirectory {
    /// `<Team ID>.dev.fnsh.notchako`.
    public static func applicationGroupIdentifier(teamIdentifier: String) -> String {
        "\(teamIdentifier).\(NotchakoHost.applicationGroupSuffix)"
    }

    /// The socket folder for this process (architecture 5.2): `ipc` inside the
    /// shared App Group container of this process's own team.
    ///
    /// Debug builds only: `NOTCHAKO_EXTENSION_IPC_DIR` wins when set, and an
    /// unsigned build falls back to a private folder in the user's caches.
    /// Release builds have neither: no team means no folder.
    public static func resolve(teamIdentifier: String?,
                               containerURL: (String) -> URL? = {
                                   FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: $0)
                               }) throws -> URL {
        #if DEBUG
        if let override = ProcessInfo.processInfo.environment["NOTCHAKO_EXTENSION_IPC_DIR"], !override.isEmpty {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        #endif
        if let teamIdentifier, ExtensionCodeRequirement.isTeamIdentifier(teamIdentifier) {
            guard let container = containerURL(applicationGroupIdentifier(teamIdentifier: teamIdentifier)) else {
                throw ExtensionError.unavailable("The shared App Group folder is not available.")
            }
            return container.appendingPathComponent(NotchakoHost.socketDirectoryName, isDirectory: true)
        }
        #if DEBUG
        let caches = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Caches/dev.fnsh.notchako.extensions-dev", isDirectory: true)
        return caches.appendingPathComponent(NotchakoHost.socketDirectoryName, isDirectory: true)
        #else
        throw ExtensionError.unavailable("This build is not signed by a team, so it cannot reach extensions.")
        #endif
    }

    /// Full path of one socket, refusing anything that does not fit `sun_path`.
    public static func socketPath(in directory: URL, socketName: String) throws -> String {
        let path = directory.appendingPathComponent("\(socketName).sock", isDirectory: false).path
        _ = try ExtensionSocketAddress(path)
        return path
    }

    /// Creates the folder (`0700`) when it is missing, then checks it.
    public static func prepare(_ directory: URL) throws {
        let path = directory.path
        var info = stat()
        if lstat(path, &info) != 0 {
            guard errno == ENOENT else { throw ExtensionSocketError.system(call: "lstat", code: errno) }
            let parent = directory.deletingLastPathComponent()
            try? FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
            if mkdir(path, 0o700) != 0, errno != EEXIST {
                throw ExtensionSocketError.system(call: "mkdir", code: errno)
            }
        }
        try check(directory)
    }

    /// Refuses a folder that is a symbolic link, is not owned by this user, or
    /// is writable by the group or by everyone.
    public static func check(_ directory: URL) throws {
        var info = stat()
        guard lstat(directory.path, &info) == 0 else {
            throw errno == ENOENT ? ExtensionSocketError.nothingListening : ExtensionSocketError.system(call: "lstat", code: errno)
        }
        let type = info.st_mode & S_IFMT
        if type == S_IFLNK { throw ExtensionSocketError.unsafeDirectory("it is a symbolic link") }
        guard type == S_IFDIR else { throw ExtensionSocketError.unsafeDirectory("it is not a folder") }
        guard info.st_uid == geteuid() else { throw ExtensionSocketError.unsafeDirectory("it belongs to another user") }
        guard info.st_mode & (S_IWGRP | S_IWOTH) == 0 else {
            throw ExtensionSocketError.unsafeDirectory("others can write to it")
        }
    }
}

/// A checked `sockaddr_un`.
struct ExtensionSocketAddress {
    static let capacity = MemoryLayout.size(ofValue: sockaddr_un().sun_path)
    var storage = sockaddr_un()

    init(_ path: String) throws {
        let bytes = Array(path.utf8)
        // One byte is kept for the terminator; a NUL inside would cut the path short.
        guard !bytes.isEmpty, bytes.count < Self.capacity, !bytes.contains(0) else {
            throw ExtensionSocketError.pathTooLong(bytes: bytes.count)
        }
        storage.sun_family = sa_family_t(AF_UNIX)
        storage.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        withUnsafeMutableBytes(of: &storage.sun_path) { raw in
            raw.copyBytes(from: bytes)
            raw[bytes.count] = 0
        }
    }

    func withSockaddr<T>(_ body: (UnsafePointer<sockaddr>, socklen_t) -> T) -> T {
        withUnsafePointer(to: storage) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { body($0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
    }
}

/// Socket options every descriptor gets: close-on-exec, no SIGPIPE, non-blocking.
private func configure(_ fd: Int32, nonBlocking: Bool) throws {
    var one: Int32 = 1
    guard fcntl(fd, F_SETFD, FD_CLOEXEC) == 0,
          setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size)) == 0 else {
        throw ExtensionSocketError.system(call: "setsockopt", code: errno)
    }
    if nonBlocking {
        let flags = fcntl(fd, F_GETFL)
        guard flags >= 0, fcntl(fd, F_SETFL, flags | O_NONBLOCK) == 0 else {
            throw ExtensionSocketError.system(call: "fcntl", code: errno)
        }
    }
}

private func newSocket() throws -> Int32 {
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { throw ExtensionSocketError.system(call: "socket", code: errno) }
    do { try configure(fd, nonBlocking: false) } catch { Darwin.close(fd); throw error }
    return fd
}

// MARK: - Connection

/// One connected Unix domain socket. Reads and writes are driven by dispatch
/// sources on a private serial queue; nothing ever spins or blocks a thread.
public final class ExtensionSocketTransport: ExtensionTransport, @unchecked Sendable {
    public let peer: ExtensionPeerCredentials

    private let fd: Int32
    private let queue = DispatchQueue(label: "dev.fnsh.notchako.extension.socket")
    private let readSource: DispatchSourceRead
    private let writeSource: DispatchSourceWrite
    private var scratch = [UInt8](repeating: 0, count: ExtensionRuntime.readChunkBytes)

    // Everything below is touched only on `queue`.
    private var readArmed = false
    private var writeArmed = false
    private var closed = false
    private var pendingRead: (maximum: Int, continuation: CheckedContinuation<Data, Error>)?
    private var pendingWrite: (data: Data, continuation: CheckedContinuation<Void, Error>)?

    /// Connects to the socket at `path`. Throws `.nothingListening` when there
    /// is no socket file or nobody accepts on it.
    public static func connect(to path: String) throws -> ExtensionSocketTransport {
        let address = try ExtensionSocketAddress(path)
        let fd = try newSocket()
        let result = address.withSockaddr { Darwin.connect(fd, $0, $1) }
        guard result == 0 else {
            let code = errno
            Darwin.close(fd)
            if code == ENOENT || code == ECONNREFUSED { throw ExtensionSocketError.nothingListening }
            throw ExtensionSocketError.system(call: "connect", code: code)
        }
        return try ExtensionSocketTransport(adopting: fd)
    }

    /// Checks the folder, then connects to `<directory>/<socketName>.sock`.
    public static func connect(directory: URL, socketName: String) throws -> ExtensionSocketTransport {
        let path = try ExtensionSocketDirectory.socketPath(in: directory, socketName: socketName)
        try ExtensionSocketDirectory.check(directory)
        return try connect(to: path)
    }

    /// Takes ownership of a connected descriptor.
    init(adopting fd: Int32) throws {
        do {
            try configure(fd, nonBlocking: true)
            peer = try Self.credentials(of: fd)
        } catch {
            Darwin.close(fd)
            throw error
        }
        self.fd = fd
        readSource = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        writeSource = DispatchSource.makeWriteSource(fileDescriptor: fd, queue: queue)

        // The descriptor is closed only after both sources are cancelled.
        let closer = DescriptorCloser(fd: fd, sources: 2)
        readSource.setCancelHandler { closer.sourceCancelled() }
        writeSource.setCancelHandler { closer.sourceCancelled() }
        readSource.setEventHandler { [weak self] in self?.attemptRead() }
        writeSource.setEventHandler { [weak self] in self?.attemptWrite() }
    }

    deinit {
        // Releasing a suspended source is not allowed, so resume before cancelling.
        if !readArmed { readSource.resume() }
        if !writeArmed { writeSource.resume() }
        readSource.cancel()
        writeSource.cancel()
    }

    public func send(_ data: Data) async throws {
        guard !data.isEmpty else { return }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async { [self] in
                guard !closed, pendingWrite == nil else {
                    continuation.resume(throwing: ExtensionError.disconnected)
                    return
                }
                pendingWrite = (data, continuation)
                attemptWrite()
            }
        }
    }

    public func receive(upTo maximumBytes: Int) async throws -> Data {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Data, Error>) in
            queue.async { [self] in
                guard !closed, pendingRead == nil else {
                    continuation.resume(throwing: ExtensionError.disconnected)
                    return
                }
                pendingRead = (max(1, min(maximumBytes, scratch.count)), continuation)
                attemptRead()
            }
        }
    }

    public func close() {
        queue.async { [self] in
            guard !closed else { return }
            closed = true
            // Wakes the peer at once, even before the sources finish cancelling.
            shutdown(fd, SHUT_RDWR)
            pendingRead?.continuation.resume(throwing: ExtensionError.disconnected)
            pendingWrite?.continuation.resume(throwing: ExtensionError.disconnected)
            pendingRead = nil
            pendingWrite = nil
            if !readArmed { readSource.resume(); readArmed = true }
            if !writeArmed { writeSource.resume(); writeArmed = true }
            readSource.cancel()
            writeSource.cancel()
        }
    }

    private func attemptRead() {
        guard let (maximum, continuation) = pendingRead, !closed else { return }
        while true {
            let count = scratch.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, maximum) }
            if count >= 0 {
                pendingRead = nil
                disarmRead()
                continuation.resume(returning: Data(scratch[0..<count]))
                return
            }
            switch errno {
            case EINTR: continue
            case EAGAIN:
                armRead()
                return
            case ECONNRESET:
                // The peer vanished; report it like any other end of stream.
                pendingRead = nil
                disarmRead()
                continuation.resume(returning: Data())
                return
            default:
                pendingRead = nil
                disarmRead()
                continuation.resume(throwing: ExtensionError.disconnected)
                return
            }
        }
    }

    private func attemptWrite() {
        guard let pending = pendingWrite, !closed else { return }
        var data = pending.data
        let continuation = pending.continuation
        while !data.isEmpty {
            let count = data.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) }
            if count > 0 {
                data = data.dropFirst(count)
                continue
            }
            if count < 0 && errno == EINTR { continue }
            if count < 0 && errno == EAGAIN {
                pendingWrite = (data, continuation)
                armWrite()
                return
            }
            pendingWrite = nil
            disarmWrite()
            continuation.resume(throwing: ExtensionError.disconnected)
            return
        }
        pendingWrite = nil
        disarmWrite()
        continuation.resume()
    }

    private func armRead() { if !readArmed { readArmed = true; readSource.resume() } }
    private func disarmRead() { if readArmed { readArmed = false; readSource.suspend() } }
    private func armWrite() { if !writeArmed { writeArmed = true; writeSource.resume() } }
    private func disarmWrite() { if writeArmed { writeArmed = false; writeSource.suspend() } }

    /// The kernel's account of the peer: its audit token, process and user.
    static func credentials(of fd: Int32) throws -> ExtensionPeerCredentials {
        var token = audit_token_t()
        var tokenLength = socklen_t(MemoryLayout<audit_token_t>.size)
        guard getsockopt(fd, SOL_LOCAL, LOCAL_PEERTOKEN, &token, &tokenLength) == 0,
              Int(tokenLength) == MemoryLayout<audit_token_t>.size else {
            throw ExtensionSocketError.system(call: "getsockopt(LOCAL_PEERTOKEN)", code: errno)
        }
        var pid: pid_t = 0
        var pidLength = socklen_t(MemoryLayout<pid_t>.size)
        if getsockopt(fd, SOL_LOCAL, LOCAL_PEERPID, &pid, &pidLength) != 0 { pid = 0 }
        var uid: uid_t = 0
        var gid: gid_t = 0
        guard getpeereid(fd, &uid, &gid) == 0 else {
            throw ExtensionSocketError.system(call: "getpeereid", code: errno)
        }
        let tokenData = withUnsafeBytes(of: &token) { Data($0) }
        return ExtensionPeerCredentials(userID: uid, processID: pid, auditToken: tokenData)
    }
}

/// Closes a descriptor once every dispatch source watching it has been cancelled.
private final class DescriptorCloser: @unchecked Sendable {
    private let fd: Int32
    private var remaining: Int
    private let lock = NSLock()

    init(fd: Int32, sources: Int) {
        self.fd = fd
        remaining = sources
    }

    func sourceCancelled() {
        let last = lock.withLock { () -> Bool in
            remaining -= 1
            return remaining == 0
        }
        if last { Darwin.close(fd) }
    }
}

// MARK: - Listener

/// The companion's listening socket, and the single-instance lock.
///
/// `<socketName>.lock` next to the socket is held with `flock` from before the
/// socket is probed, cleared or bound until `close`, so two copies starting
/// at once cannot both decide the socket is stale. A second copy that finds a
/// live, trusted listener fails with `.alreadyListening`; one that finds an
/// untrusted listener fails with `.socketOccupiedByUntrustedProcess`.
public final class ExtensionSocketListener: @unchecked Sendable {
    /// How long a copy waits for another one that holds the lock but is not
    /// listening yet (it is between taking the lock and `listen`).
    static let lockWait: Duration = .seconds(2)

    public let path: String

    private let fd: Int32
    private let lockFD: Int32
    private let queue = DispatchQueue(label: "dev.fnsh.notchako.extension.listener")
    private let identity: (device: dev_t, inode: ino_t)
    // Touched only on `queue`.
    private var source: DispatchSourceRead?
    private var closed = false

    /// Prepares the folder, takes the lock, clears a stale socket file, binds
    /// `0600` and listens. A listener already on the path counts as another
    /// copy without any check; companions use the variant with a check.
    public convenience init(directory: URL, socketName: String) throws {
        try self.init(directory: directory, socketName: socketName, isTrustedOccupant: nil)
    }

    /// - Parameter isTrustedOccupant: asked about a process found listening on
    ///   the path already. `true` means it is another copy of this app
    ///   (`.alreadyListening`); `false` gives `.socketOccupiedByUntrustedProcess`.
    ///   `nil` trusts any listener.
    public init(directory: URL, socketName: String,
                isTrustedOccupant: ((ExtensionPeerCredentials) -> Bool)?) throws {
        let path = try ExtensionSocketDirectory.socketPath(in: directory, socketName: socketName)
        let address = try ExtensionSocketAddress(path)
        try ExtensionSocketDirectory.prepare(directory)
        let judge: (ExtensionPeerCredentials) -> Bool = isTrustedOccupant ?? { _ in true }
        let lockFD = try Self.takeLock(directory.appendingPathComponent("\(socketName).lock", isDirectory: false).path,
                                       socketPath: path, isTrustedOccupant: judge)

        let fd: Int32
        do {
            try Self.clearStaleSocket(at: path, isTrustedOccupant: judge)
            fd = try newSocket()
        } catch {
            Darwin.close(lockFD)
            throw error
        }
        do {
            guard address.withSockaddr({ bind(fd, $0, $1) }) == 0 else {
                // Under the lock only a process that ignores it can be here first.
                throw errno == EADDRINUSE || errno == EEXIST ? ExtensionSocketError.alreadyListening
                    : ExtensionSocketError.system(call: "bind", code: errno)
            }
            guard chmod(path, 0o600) == 0 else { throw ExtensionSocketError.system(call: "chmod", code: errno) }
            var info = stat()
            guard lstat(path, &info) == 0 else { throw ExtensionSocketError.system(call: "lstat", code: errno) }
            identity = (info.st_dev, info.st_ino)
            guard listen(fd, 4) == 0 else { throw ExtensionSocketError.system(call: "listen", code: errno) }
            try configure(fd, nonBlocking: true)
        } catch {
            Darwin.close(fd)
            Darwin.close(lockFD)
            throw error
        }
        self.fd = fd
        self.lockFD = lockFD
        self.path = path
    }

    /// Opens and locks the lock file. When another copy holds it, whoever
    /// answers on the socket decides; a holder that never starts listening
    /// within `lockWait` still counts as another copy.
    private static func takeLock(_ lockPath: String, socketPath: String,
                                 isTrustedOccupant: (ExtensionPeerCredentials) -> Bool) throws -> Int32 {
        let lockFD = open(lockPath, O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK, 0o600)
        guard lockFD >= 0 else {
            if errno == ELOOP { throw ExtensionSocketError.pathOccupied("the lock file is a symbolic link") }
            throw ExtensionSocketError.system(call: "open", code: errno)
        }
        do {
            guard fchmod(lockFD, 0o600) == 0 else { throw ExtensionSocketError.system(call: "fchmod", code: errno) }
            let clock = ContinuousClock()
            let deadline = clock.now.advanced(by: lockWait)
            while flock(lockFD, LOCK_EX | LOCK_NB) != 0 {
                guard errno == EWOULDBLOCK || errno == EINTR else { throw ExtensionSocketError.system(call: "flock", code: errno) }
                if let occupant = liveOccupant(at: socketPath) {
                    throw isTrustedOccupant(occupant) ? ExtensionSocketError.alreadyListening
                        : ExtensionSocketError.socketOccupiedByUntrustedProcess
                }
                guard clock.now < deadline else { throw ExtensionSocketError.alreadyListening }
                usleep(5_000)
            }
            return lockFD
        } catch {
            Darwin.close(lockFD)
            throw error
        }
    }

    /// The process accepting on `path`, if any.
    private static func liveOccupant(at path: String) -> ExtensionPeerCredentials? {
        guard let probe = try? ExtensionSocketTransport.connect(to: path) else { return nil }
        defer { probe.close() }
        return probe.peer
    }

    deinit {
        if !closed {
            if source == nil { Darwin.close(fd) }
            Darwin.close(lockFD)
        }
    }

    /// Hands every accepted connection to `handler`, on a private queue.
    /// Call once.
    public func start(_ handler: @escaping @Sendable (ExtensionSocketTransport) -> Void) {
        queue.async { [self] in
            guard !closed, source == nil else { return }
            let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
            let fd = fd
            source.setEventHandler {
                while true {
                    let client = accept(fd, nil, nil)
                    if client < 0 {
                        if errno == EINTR { continue }
                        return
                    }
                    if let transport = try? ExtensionSocketTransport(adopting: client) { handler(transport) }
                }
            }
            source.setCancelHandler { Darwin.close(fd) }
            self.source = source
            source.resume()
        }
    }

    /// Stops listening and removes the socket file, if it is still ours.
    public func close() {
        queue.sync {
            guard !closed else { return }
            closed = true
            var info = stat()
            if lstat(path, &info) == 0, info.st_dev == identity.device, info.st_ino == identity.inode {
                unlink(path)
            }
            if let source { source.cancel() } else { Darwin.close(fd) }
            // The lock goes last, so the next copy finds the socket gone.
            // The lock file stays: removing it would let two copies lock two different files.
            Darwin.close(lockFD)
        }
    }

    /// A socket file left by a copy that crashed is removed, but only when it
    /// is a socket, belongs to this user and nobody answers on it.
    static func clearStaleSocket(at path: String,
                                 isTrustedOccupant: (ExtensionPeerCredentials) -> Bool = { _ in true }) throws {
        var info = stat()
        guard lstat(path, &info) == 0 else {
            if errno == ENOENT { return }
            throw ExtensionSocketError.system(call: "lstat", code: errno)
        }
        guard info.st_mode & S_IFMT == S_IFSOCK else { throw ExtensionSocketError.pathOccupied("it is not a socket") }
        guard info.st_uid == geteuid() else { throw ExtensionSocketError.pathOccupied("it belongs to another user") }
        do {
            let probe = try ExtensionSocketTransport.connect(to: path)
            let occupant = probe.peer
            probe.close()
            throw isTrustedOccupant(occupant) ? ExtensionSocketError.alreadyListening
                : ExtensionSocketError.socketOccupiedByUntrustedProcess
        } catch ExtensionSocketError.nothingListening {
            guard unlink(path) == 0 || errno == ENOENT else { throw ExtensionSocketError.system(call: "unlink", code: errno) }
        }
    }
}
