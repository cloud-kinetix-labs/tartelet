import Foundation
import ShellDomain

public struct ProcessShell: Shell {
    public init() {}

    public func runExecutable(
        atPath executablePath: String,
        withArguments arguments: [String],
        environment: [String: String]
    ) async throws -> String {
        let process = Process()
        let sendableProcess = SendableProcess(process)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                // Reading blocks until the process exits. On GCD, a process that never exits holds a GCD thread rather
                // than one of the few concurrency threads the timeouts and cancellations that would stop it run on.
                DispatchQueue.global(qos: .utility).async {
                    continuation.resume(with: Result {
                        try run(process, sendableProcess, executablePath: executablePath, arguments: arguments, environment: environment)
                    })
                }
            }
        } onCancel: {
            sendableProcess.cancel()
        }
    }
}

private extension ProcessShell {
    func run(
        _ process: Process,
        _ sendableProcess: SendableProcess,
        executablePath: String,
        arguments: [String],
        environment: [String: String]
    ) throws -> String {
        let pipe = Pipe()
        process.standardOutput = pipe
        process.arguments = arguments
        process.launchPath = executablePath
        process.standardInput = nil
        process.environment = environment
        try process.run()
        // A cancellation that came before the launch found nothing to stop.
        if sendableProcess.isCancelled {
            process.terminate()
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        // Explicitly close the pipe file handle to prevent running out of file descriptors.
        // See https://github.com/swiftlang/swift/issues/57827
        try pipe.fileHandleForReading.close()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw ProcessShellError.unexpectedTerminationStatus(process.terminationStatus)
        }
        return String(data: data, encoding: .utf8) ?? ""
    }
}
