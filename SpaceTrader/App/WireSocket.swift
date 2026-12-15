#if os(macOS)
import Darwin
import Foundation

/// Same-user IPC inside the app container. This is a private, length-prefixed
/// channel for one tool call per connection. Only the helper speaks MCP.
enum WireSocket {
    static let path = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".orbit-wire").path
    static let limit = 1_200_000

    enum Failure: LocalizedError {
        case busy, unavailable, address, truncated

        var errorDescription: String? {
            switch self {
            case .busy: "Another game window is hosting the Wire. Turn access off there first."
            case .unavailable: "Open the game and enable agent access in System Wire → Library."
            case .address: "The local Wire connection could not open in this app container."
            case .truncated: "The Wire connection ended. Retry with the same request ID."
            }
        }
    }

    static func make() throws -> Int32 {
        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw Failure.address }
        configure(fd)
        return fd
    }

    static func configure(_ fd: Int32) {
        var seconds = timeval(tv_sec: 30, tv_usec: 0), yes: Int32 = 1
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size))
        for option in [SO_RCVTIMEO, SO_SNDTIMEO] {
            setsockopt(fd, SOL_SOCKET, option, &seconds, socklen_t(MemoryLayout<timeval>.size))
        }
    }

    static func sameUser(_ fd: Int32) -> Bool {
        var uid: uid_t = 0, gid: gid_t = 0
        return getpeereid(fd, &uid, &gid) == 0 && uid == geteuid()
    }

    static func address(_ path: String, _ action: (UnsafePointer<sockaddr>, socklen_t) -> Int32) throws -> Int32 {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let size = MemoryLayout<sockaddr_un>.size
        address.sun_len = UInt8(size)
        try withUnsafeMutableBytes(of: &address.sun_path) { buffer in
            guard path.utf8.count < buffer.count else { throw Failure.address }
            buffer.copyBytes(from: path.utf8)
        }
        return withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { action($0, socklen_t(size)) }
        }
    }

    static func call(_ request: Data, at path: String = path) throws -> Data {
        let fd = try make()
        defer { close(fd) }
        guard try address(path, { connect(fd, $0, $1) }) == 0, sameUser(fd) else { throw Failure.unavailable }
        try write(request, to: fd)
        return try read(from: fd)
    }

    static func write(_ data: Data, to fd: Int32) throws {
        guard !data.isEmpty, data.count <= limit else { throw Failure.truncated }
        var length = UInt32(data.count).bigEndian
        let payload = withUnsafeBytes(of: &length) { Data($0) } + data
        try payload.withUnsafeBytes { buffer in
            var sent = 0
            while sent < buffer.count {
                let count = send(fd, buffer.baseAddress!.advanced(by: sent), buffer.count - sent, 0)
                if count < 0, errno == EINTR { continue }
                guard count > 0 else { throw Failure.truncated }
                sent += count
            }
        }
    }

    static func read(from fd: Int32) throws -> Data {
        func receive(_ count: Int) throws -> Data {
            var bytes = Data(count: count)
            try bytes.withUnsafeMutableBytes { buffer in
                var offset = 0
                while offset < count {
                    let length = recv(fd, buffer.baseAddress!.advanced(by: offset), count - offset, 0)
                    if length < 0, errno == EINTR { continue }
                    guard length > 0 else { throw Failure.truncated }
                    offset += length
                }
            }
            return bytes
        }
        let count = try receive(4).reduce(0) { ($0 << 8) | Int($1) }
        guard (1...limit).contains(count) else { throw Failure.truncated }
        return try receive(count)
    }
}

/// The source owns its descriptor until cancellation finishes. Its handler
/// captures only the descriptor and the caller's weak, session-bound closure.
final class WireListener {
    private let source: any DispatchSourceRead
    private let path: String

    init(at path: String = WireSocket.path,
         handle: @escaping @MainActor @Sendable (Data) async -> Data) throws {
        let fd = try WireSocket.make()
        do {
            var info = stat()
            if lstat(path, &info) == 0 {
                // A crash can leave an unbound socket. Never replace a file,
                // symlink, foreign socket or a running game's listener.
                guard info.st_uid == geteuid(), (info.st_mode & S_IFMT) == S_IFSOCK else {
                    throw WireSocket.Failure.address
                }
                let probe = try WireSocket.make()
                defer { close(probe) }
                guard try WireSocket.address(path, { connect(probe, $0, $1) }) < 0,
                      errno == ECONNREFUSED, unlink(path) == 0 else { throw WireSocket.Failure.busy }
            }
            guard try WireSocket.address(path, { bind(fd, $0, $1) }) == 0 else { throw WireSocket.Failure.address }
            guard chmod(path, 0o600) == 0, listen(fd, 4) == 0, fcntl(fd, F_SETFL, O_NONBLOCK) == 0 else {
                unlink(path)
                throw WireSocket.Failure.address
            }
        } catch {
            close(fd)
            throw error
        }
        self.path = path
        source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .global(qos: .utility))
        let capacity = DispatchSemaphore(value: 4)
        source.setEventHandler {
            let peer = accept(fd, nil, nil)
            guard peer >= 0 else { return }
            guard WireSocket.sameUser(peer), capacity.wait(timeout: .now()) == .success else {
                close(peer)
                return
            }
            Task.detached(priority: .utility) {
                defer { close(peer); capacity.signal() }
                WireSocket.configure(peer)
                guard fcntl(peer, F_SETFL, 0) == 0, let data = try? WireSocket.read(from: peer) else { return }
                let result = await handle(data)
                try? WireSocket.write(result, to: peer)
            }
        }
        source.setCancelHandler { close(fd) }
        source.resume()
    }

    deinit {
        unlink(path)
        source.cancel()
    }
}
#endif
