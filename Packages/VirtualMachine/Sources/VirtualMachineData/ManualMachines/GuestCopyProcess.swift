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
        stdoutFile: URL? = nil
    ) async throws -> Outcome {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                do {
                    continuation.resume(
                        returning: try runSync(
                            executable: executable, arguments: arguments, environment: environment,
                            stdinFile: stdinFile, stdoutFile: stdoutFile
                        )
                    )
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private static func runSync(
        executable: String,
        arguments: [String],
        environment: [String: String],
        stdinFile: URL?,
        stdoutFile: URL?
    ) throws -> Outcome {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        if !environment.isEmpty {
            process.environment = ProcessInfo.processInfo.environment.merging(environment) { _, new in new }
        }
        let stderr = Pipe()
        process.standardError = stderr
        var stdinHandle: FileHandle?
        var stdoutHandle: FileHandle?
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
        do {
            try process.run()
        } catch {
            throw GuestCopyProcessError.couldNotRun(error.localizedDescription)
        }
        let errBox = ErrorBox()
        let drained = DispatchGroup()
        drained.enter()
        DispatchQueue.global(qos: .utility).async {
            errBox.data = stderr.fileHandleForReading.readDataToEndOfFile()
            drained.leave()
        }
        let timedOut = TimeoutFlag()
        let watchdog = DispatchWorkItem {
            guard process.isRunning else {
                return
            }
            timedOut.mark()
            process.terminate()
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 2) {
                if process.isRunning {
                    kill(process.processIdentifier, SIGKILL)
                }
            }
        }
        DispatchQueue.global(qos: .utility).asyncAfter(
            deadline: .now() + .seconds(Int(timeout.components.seconds)), execute: watchdog
        )
        process.waitUntilExit()
        watchdog.cancel()
        drained.wait()
        try? stdinHandle?.close()
        try? stdoutHandle?.close()
        if timedOut.marked {
            throw GuestCopyProcessError.timedOut
        }
        return Outcome(exitCode: process.terminationStatus, stderr: String(decoding: errBox.data, as: UTF8.self))
    }
}

private final class ErrorBox: @unchecked Sendable {
    var data = Data()
}

private final class TimeoutFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false

    func mark() {
        lock.withLock { value = true }
    }

    var marked: Bool {
        lock.withLock { value }
    }
}
