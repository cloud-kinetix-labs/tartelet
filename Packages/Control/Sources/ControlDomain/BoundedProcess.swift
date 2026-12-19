import Darwin
import Foundation

/// A child process that is stopped at a deadline.
///
/// Reading stops with it. A process that ends, or is killed, can leave a child of its own holding its output pipes
/// open, and waiting for those pipes to close would wait for that child instead.
enum BoundedProcess {
    /// Bytes kept from each of stdout and stderr. Extra output is drained and discarded.
    static let outputLimit = 64 << 20

    struct Outcome {
        var exit: Int32
        var stdout: Data
        var stderr: Data
        var timedOut: Bool
        var truncated: Bool
    }

    /// Runs on a dispatch thread, so asking several hosts at once never holds up the cooperative pool.
    static func run(
        _ executable: String, _ arguments: [String], deadline: TimeInterval, outputLimit: Int = Self.outputLimit
    ) async -> Outcome {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(
                    returning: runBlocking(executable, arguments, deadline: deadline, outputLimit: outputLimit)
                )
            }
        }
    }

    static func runBlocking(
        _ executable: String, _ arguments: [String], deadline: TimeInterval, outputLimit: Int = Self.outputLimit
    ) -> Outcome {
        let process = Process()
        let output = Pipe()
        let errors = Pipe()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = errors
        do {
            try process.run()
        } catch {
            return Outcome(
                exit: 127, stdout: Data(),
                stderr: Data("\(executable) could not be run: \(error.localizedDescription)\n".utf8),
                timedOut: false, truncated: false
            )
        }
        var streams = [
            Stream(output.fileHandleForReading, limit: outputLimit),
            Stream(errors.fileHandleForReading, limit: outputLimit)
        ]
        let started = ProcessInfo.processInfo.systemUptime
        var timedOut = false
        var killAt: TimeInterval?
        var exitedAt: TimeInterval?
        while true {
            let now = ProcessInfo.processInfo.systemUptime
            if process.isRunning {
                if !timedOut, now - started >= deadline {
                    timedOut = true
                    process.terminate()
                    killAt = now + 2
                }
                if let killAt, now >= killAt {
                    kill(process.processIdentifier, SIGKILL)
                }
            } else if exitedAt == nil {
                exitedAt = now
            }
            for index in streams.indices {
                streams[index].drain()
            }
            if let exitedAt, streams.allSatisfy({ !$0.isOpen }) || now - exitedAt >= (timedOut ? 0.2 : 1) {
                break
            }
            wait(for: streams)
        }
        return Outcome(
            exit: process.terminationStatus, stdout: streams[0].data, stderr: streams[1].data, timedOut: timedOut,
            truncated: streams.contains(where: \.truncated)
        )
    }

    private static func wait(for streams: [Stream]) {
        var descriptors = streams.filter(\.isOpen).map { pollfd(fd: $0.descriptor, events: Int16(POLLIN), revents: 0) }
        if descriptors.isEmpty {
            Thread.sleep(forTimeInterval: 0.05)
        } else {
            _ = poll(&descriptors, nfds_t(descriptors.count), 100)
        }
    }

    private struct Stream {
        let descriptor: Int32
        let limit: Int
        var data = Data()
        var isOpen = true
        var truncated = false

        init(_ handle: FileHandle, limit: Int) {
            descriptor = handle.fileDescriptor
            self.limit = limit
            _ = fcntl(descriptor, F_SETFL, fcntl(descriptor, F_GETFL) | O_NONBLOCK)
        }

        mutating func drain() {
            var buffer = [UInt8](repeating: 0, count: 1 << 16)
            while isOpen {
                let count = read(descriptor, &buffer, buffer.count)
                if count > 0 {
                    let room = max(0, limit - data.count)
                    if room > 0 {
                        data.append(buffer, count: min(count, room))
                    }
                    if count > room {
                        truncated = true
                    }
                } else if count == 0 {
                    isOpen = false
                } else if errno != EINTR {
                    isOpen = errno == EAGAIN
                    return
                }
            }
        }
    }
}
