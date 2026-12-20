import Darwin
import Foundation

/// The few POSIX calls both ends need, on blocking stream sockets.
public enum UnixSocket {
    public static func make() -> Int32 {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        if fd >= 0 {
            var on: Int32 = 1
            setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        }
        return fd
    }

    /// Runs `body` with the socket address of `path`; nil when the path does not fit `sun_path`.
    public static func withAddress<T>(_ path: String, _ body: (UnsafePointer<sockaddr>, socklen_t) -> T) -> T? {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count <= ControlSocket.maximumPathBytes else {
            return nil
        }
        withUnsafeMutableBytes(of: &address.sun_path) { buffer in
            buffer.copyBytes(from: bytes)
        }
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        return withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { body($0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
    }

    /// Connects `fd` to `path`; the errno on failure.
    public static func connect(_ fd: Int32, to path: String) -> Int32? {
        let result = withAddress(path) { Darwin.connect(fd, $0, $1) }
        guard let result else {
            return ENAMETOOLONG
        }
        return result == 0 ? nil : errno
    }

    /// The user the process at the other end runs as, or nil when the system does not say.
    public static func peerUID(_ fd: Int32) -> uid_t? {
        var uid = uid_t()
        var gid = gid_t()
        return getpeereid(fd, &uid, &gid) == 0 ? uid : nil
    }

    /// The process at the other end of a connected Unix socket, or nil when the system does not say.
    public static func peerPID(_ fd: Int32) -> pid_t? {
        var pid = pid_t()
        var length = socklen_t(MemoryLayout<pid_t>.size)
        // SOL_LOCAL / LOCAL_PEERPID: Darwin reports the connecting process on a Unix socket.
        let local: Int32 = 0
        let peerPID: Int32 = 0x002
        guard getsockopt(fd, local, peerPID, &pid, &length) == 0, pid > 0 else {
            return nil
        }
        return pid
    }

    /// The last path component of the peer's executable, or `unknown` when it cannot be read.
    public static func processName(_ pid: pid_t) -> String {
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        let length = proc_pidpath(pid, &buffer, UInt32(MAXPATHLEN))
        guard length > 0 else {
            return "unknown"
        }
        let path = String(cString: buffer)
        return URL(fileURLWithPath: path).lastPathComponent
    }

    /// Caller identity for a connected control socket.
    public static func caller(_ fd: Int32) -> ControlCaller {
        let pid = peerPID(fd) ?? 0
        let uid = peerUID(fd) ?? 0
        let name = pid > 0 ? processName(pid) : "unknown"
        return ControlCaller(pid: pid, uid: uid, name: name)
    }

    /// Gives up on a write that waits longer than `timeout`, so a peer that never reads cannot hold a thread for good.
    public static func limitWrites(_ fd: Int32, to timeout: Duration) {
        let parts = timeout.components
        var value = timeval(tv_sec: Int(parts.seconds), tv_usec: Int32(parts.attoseconds / 1_000_000_000_000))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &value, socklen_t(MemoryLayout<timeval>.size))
    }

    public static func writeAll(_ fd: Int32, _ data: Data) -> Bool {
        data.withUnsafeBytes { buffer in
            var offset = 0
            while offset < buffer.count {
                let written = write(fd, buffer.baseAddress! + offset, buffer.count - offset)
                if written < 0 {
                    if errno == EINTR {
                        continue
                    }
                    return false
                }
                offset += written
            }
            return true
        }
    }

    public enum Wake: Equatable {
        case answered
        case hungUp
        case timedOut
    }

    /// Blocks until `signal` becomes readable or the peer of `connection` has closed it. A peer that only closed its
    /// sending side (`shutdown(SHUT_WR)`) still waits for its answer, and poll reports both the same way, so after end
    /// of input an empty write tells them apart: it fails with EPIPE only once the peer has closed the connection.
    /// Gives up with `.timedOut` once `deadline` passes, so a handler that never finishes cannot hold the caller for good.
    public static func wait(for signal: Int32, orHangupOf connection: Int32, until deadline: ContinuousClock.Instant) -> Wake {
        var descriptors = [
            pollfd(fd: signal, events: Int16(POLLIN), revents: 0),
            pollfd(fd: connection, events: Int16(POLLIN), revents: 0)
        ]
        var buffer = [UInt8](repeating: 0, count: 256)
        var inputEnded = false
        while true {
            let remaining = ContinuousClock.now.duration(to: deadline)
            guard remaining > .zero else {
                return .timedOut
            }
            // Once input ended, the connection stays readable for good: look at it every tick instead of spinning.
            let tick = Int32(min((remaining / .milliseconds(1)).rounded(.up), inputEnded ? 100 : Double(Int32.max)))
            if poll(&descriptors, inputEnded ? 1 : 2, tick) < 0 {
                if errno == EINTR {
                    continue
                }
                return .hungUp
            }
            if descriptors[0].revents != 0 {
                return .answered
            }
            if !inputEnded, descriptors[1].revents != 0 {
                let count = Darwin.read(connection, &buffer, buffer.count)
                if count < 0, errno != EINTR, errno != EAGAIN {
                    return .hungUp
                }
                inputEnded = count == 0
            }
            if inputEnded, peerClosed(connection) {
                return .hungUp
            }
        }
    }

    /// True once the peer of `connection` has closed it altogether, as a command that went away has. A peer that only
    /// ended its input keeps the connection: an empty write then succeeds, and fails with EPIPE only once it is closed.
    public static func peerClosed(_ connection: Int32) -> Bool {
        var byte: UInt8 = 0
        guard Darwin.write(connection, &byte, 0) < 0 else {
            return false
        }
        return errno != EINTR && errno != EAGAIN
    }

    public enum ReadEnd: Equatable {
        case complete(Data)
        case timedOut(Data)
        case tooLarge
        case failed(Int32)
    }

    /// Reads until `stop` says the data is complete, the peer closes, `limit` bytes pass or `deadline` arrives.
    public static func read(
        _ fd: Int32,
        until deadline: ContinuousClock.Instant,
        limit: Int,
        stop: (Data) -> Bool = { _ in false }
    ) -> ReadEnd {
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 1 << 14)
        while true {
            let remaining = ContinuousClock.now.duration(to: deadline)
            guard remaining > .zero else {
                return .timedOut(data)
            }
            var pollfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let milliseconds = Int32(min((remaining / .milliseconds(1)).rounded(.up), Double(Int32.max)))
            let ready = poll(&pollfd, 1, milliseconds)
            if ready < 0 {
                if errno == EINTR {
                    continue
                }
                return .failed(errno)
            }
            guard ready > 0 else {
                continue
            }
            let count = Darwin.read(fd, &buffer, buffer.count)
            if count < 0 {
                if errno == EINTR || errno == EAGAIN {
                    continue
                }
                return .failed(errno)
            }
            if count == 0 {
                return .complete(data)
            }
            data.append(contentsOf: buffer[0 ..< count])
            // What follows the end in the same read belongs to whoever reads next, so the limit is judged after it.
            if stop(data) {
                return .complete(data)
            }
            if data.count > limit {
                return .tooLarge
            }
        }
    }
}
