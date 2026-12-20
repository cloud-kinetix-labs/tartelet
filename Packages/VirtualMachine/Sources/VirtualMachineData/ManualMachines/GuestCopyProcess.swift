import Darwin
import Foundation
import VirtualMachineDomain

enum GuestCopyProcessError: Error {
    case timedOut
    case couldNotRun(String)
}

/// Runs a host or Tart process for a file copy: binary stdin and stdout, with stderr kept as text.
enum GuestCopyProcess {
    struct Outcome {
        var exitCode: Int32
        var stderr: String
    }

    static let timeout: Duration = .seconds(540)

    static func run(
        executable: String,
        arguments: [String],
        environment: [String: String] = [:],
        stdinFile: URL? = nil,
        stdoutFile: URL? = nil,
        cancellable: Bool = true,
        timeout: Duration = Self.timeout
    ) async throws -> Outcome {
        let running = try RunningCopy(
            executable: executable, arguments: arguments, environment: environment,
            stdinFile: stdinFile, stdoutFile: stdoutFile
        )
        let watchdog = Task {
            try await Task.sleep(for: timeout)
            running.endForTimeout()
        }
        defer { watchdog.cancel() }
        if cancellable {
            try await withTaskCancellationHandler {
                try await running.wait()
            } onCancel: {
                running.end()
            }
        } else {
            try await running.wait()
        }
        if running.timedOut {
            throw GuestCopyProcessError.timedOut
        }
        if cancellable, running.wasEnded {
            throw CancellationError()
        }
        return running.outcome
    }
}

/// One copy process: its streams, whether its end was asked for, and the wait for that end.
private final class RunningCopy: @unchecked Sendable {
    private let process = Process()
    private let ended = DispatchSemaphore(value: 0)
    private let drained = DispatchGroup()
    private let errBox = ErrorBox()
    private let lock = NSLock()
    private var askedToStop = false
    private var timedOutFlag = false
    private var stdinHandle: FileHandle?
    private var stdoutHandle: FileHandle?

    init(
        executable: String, arguments: [String], environment: [String: String], stdinFile: URL?, stdoutFile: URL?
    ) throws {
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        if !environment.isEmpty {
            process.environment = ProcessInfo.processInfo.environment.merging(environment) { _, new in new }
        }
        let stderr = Pipe()
        process.standardError = stderr
        if let stdinFile {
            stdinHandle = try FileHandle(forReadingFrom: stdinFile)
            process.standardInput = stdinHandle
        } else {
            process.standardInput = FileHandle.nullDevice
        }
        if let stdoutFile {
            FileManager.default.createFile(atPath: stdoutFile.path, contents: nil)
            stdoutHandle = try FileHandle(forWritingTo: stdoutFile)
            process.standardOutput = stdoutHandle
        } else {
            process.standardOutput = FileHandle.nullDevice
        }
        let ended = ended
        process.terminationHandler = { _ in ended.signal() }
        do {
            try process.run()
        } catch {
            process.terminationHandler = nil
            throw GuestCopyProcessError.couldNotRun(error.localizedDescription)
        }
        drained.enter()
        DispatchQueue.global(qos: .utility).async { [errBox, drained] in
            errBox.data = stderr.fileHandleForReading.readDataToEndOfFile()
            drained.leave()
        }
    }

    func wait() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            DispatchQueue.global(qos: .utility).async {
                self.ended.wait()
                self.drained.wait()
                continuation.resume()
            }
        }
        try? stdinHandle?.close()
        try? stdoutHandle?.close()
    }

    func endForTimeout() {
        lock.withLock { timedOutFlag = true }
        end()
    }

    func end() {
        let first = lock.withLock {
            let was = !askedToStop
            askedToStop = true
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

    var timedOut: Bool {
        lock.withLock { timedOutFlag }
    }

    var wasEnded: Bool {
        lock.withLock { askedToStop }
    }

    var outcome: GuestCopyProcess.Outcome {
        GuestCopyProcess.Outcome(exitCode: process.terminationStatus, stderr: String(decoding: errBox.data, as: UTF8.self))
    }
}

private final class ErrorBox: @unchecked Sendable {
    var data = Data()
}
