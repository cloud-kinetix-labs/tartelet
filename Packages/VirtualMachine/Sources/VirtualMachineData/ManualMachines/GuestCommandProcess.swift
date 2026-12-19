import Darwin
import Foundation
import VirtualMachineDomain

enum GuestCommandProcessError: Error {
    /// The command outlasted its timeout, or whoever waited for it left, and its Tart session was ended.
    case timedOut
    case couldNotRun(String)
}

/// Runs `tart exec` to its end, each stream on a thread of its own, so a guest that writes a lot before it reads is
/// never left waiting on a full pipe.
enum GuestCommandProcess {
    static func run(
        executable: String, arguments: [String], environment: [String: String], command: GuestCommand
    ) async throws -> GuestCommandResult {
        let session = try start(executable: executable, arguments: arguments, environment: environment, input: command.standardInput)
        let watchdog = Task {
            try await Task.sleep(for: command.timeout)
            session.ending.end()
        }
        defer { watchdog.cancel() }
        try await withTaskCancellationHandler {
            // Reading blocks until the process exits. On GCD, a process that never exits holds a GCD thread rather than
            // one of the few concurrency threads the watchdog and the cancellation that would stop it run on.
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                session.threads.async {
                    session.ended.wait()
                    session.drained.wait()
                    continuation.resume()
                }
            }
        } onCancel: {
            session.ending.end()
        }
        // A process that was asked to stop but exited on its own first still answers for itself.
        if session.ending.wasEnded, session.process.terminationReason == .uncaughtSignal {
            throw GuestCommandProcessError.timedOut
        }
        return GuestCommandResult(
            exitCode: session.process.terminationStatus, stdout: session.output.text, stderr: session.errors.text,
            stdoutTruncated: session.output.truncated, stderrTruncated: session.errors.truncated
        )
    }

    /// Launches the process with its three pipes and starts the threads that feed its input and drain its outputs.
    private static func start(executable: String, arguments: [String], environment: [String: String], input: Data) throws -> Session {
        let process = Process()
        let feeder = Pipe()
        let stdout = Pipe()
        let stderr = Pipe()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.environment = environment
        process.standardInput = feeder
        process.standardOutput = stdout
        process.standardError = stderr
        let session = Session(process: process)
        // The handler holds only the semaphore: through the session it would keep the process, and so itself, for good.
        let ended = session.ended
        process.terminationHandler = { _ in ended.signal() }
        do {
            try process.run()
        } catch {
            throw GuestCommandProcessError.couldNotRun(error.localizedDescription)
        }
        // The guest reads from its own end. Ours still open would keep a write waiting for good once the guest left.
        try? feeder.fileHandleForReading.close()
        // A command that leaves without reading its input breaks the pipe, which must end that write and not this process.
        _ = fcntl(feeder.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        session.threads.async {
            write(feeder.fileHandleForWriting.fileDescriptor, input)
            try? feeder.fileHandleForWriting.close()
        }
        for (pipe, kept) in [(stdout, session.output), (stderr, session.errors)] {
            session.threads.async(group: session.drained) {
                drain(pipe.fileHandleForReading.fileDescriptor, into: kept)
                try? pipe.fileHandleForReading.close()
            }
        }
        return session
    }

    static func write(_ fd: Int32, _ data: Data) {
        data.withUnsafeBytes { buffer in
            var offset = 0
            while offset < buffer.count {
                let count = Darwin.write(fd, buffer.baseAddress! + offset, buffer.count - offset)
                if count < 0 {
                    if errno == EINTR {
                        continue
                    }
                    return
                }
                offset += count
            }
        }
    }

    fileprivate static func drain(_ fd: Int32, into kept: KeptOutput) {
        var buffer = [UInt8](repeating: 0, count: 1 << 16)
        while true {
            let count = read(fd, &buffer, buffer.count)
            if count < 0 {
                if errno == EINTR {
                    continue
                }
                return
            }
            if count == 0 {
                return
            }
            kept.append(Data(buffer[0 ..< count]))
        }
    }
}

/// One running process: what it printed, whether its end was asked for, and the threads still busy with its streams.
private final class Session: @unchecked Sendable {
    let process: Process
    let ending: Ending
    let output = KeptOutput(limit: GuestCommand.outputLimit)
    let errors = KeptOutput(limit: GuestCommand.outputLimit)
    let ended = DispatchSemaphore(value: 0)
    let drained = DispatchGroup()
    let threads = DispatchQueue(label: "dk.shape.Tartelet.guestCommand", qos: .utility, attributes: .concurrent)

    init(process: Process) {
        self.process = process
        ending = Ending(process)
    }
}

/// The start of a stream up to `limit`; the rest is read and dropped, so the writer is never held back.
private final class KeptOutput: @unchecked Sendable {
    private let lock = NSLock()
    private let limit: Int
    private var kept = Data()
    private var dropped = false

    init(limit: Int) {
        self.limit = limit
    }

    func append(_ data: Data) {
        lock.withLock {
            let room = max(0, limit - kept.count)
            kept.append(data.prefix(room))
            dropped = dropped || data.count > room
        }
    }

    var text: String {
        lock.withLock { String(decoding: kept, as: UTF8.self) }
    }

    var truncated: Bool {
        lock.withLock { dropped }
    }
}

/// Ends the process on request: asked first, then forced, so a Tart that ignores the ask cannot hold this Mac.
private final class Ending: @unchecked Sendable {
    private let process: Process
    private let lock = NSLock()
    private var ended = false

    init(_ process: Process) {
        self.process = process
    }

    func end() {
        let first = lock.withLock {
            let was = !ended
            ended = true
            return was
        }
        guard first, process.isRunning else {
            return
        }
        process.terminate()
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 2) { [process] in
            if process.isRunning {
                kill(process.processIdentifier, SIGKILL)
            }
        }
    }

    var wasEnded: Bool {
        lock.withLock { ended }
    }
}
