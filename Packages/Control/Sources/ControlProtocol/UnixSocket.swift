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
            if data.count > limit {
                return .tooLarge
            }
            if stop(data) {
                return .complete(data)
            }
        }
    }
}
