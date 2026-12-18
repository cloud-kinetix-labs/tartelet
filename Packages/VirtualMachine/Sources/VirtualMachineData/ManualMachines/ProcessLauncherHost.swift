import Foundation
import VirtualMachineDomain

/// Runs a launcher command with `/bin/sh -c`, so `~` and quoting work the way they do in the operator's terminal.
/// Output goes to a temporary file rather than a pipe: a launcher that leaves a background helper holding its output
/// open would otherwise keep a pipe from ever reaching its end.
public final class ProcessLauncherHost: LauncherHost, @unchecked Sendable {
    private static let maximumOutputBytes = 8 << 10
    private static let headBytes = 1 << 10

    private let environment: [String: String]

    /// A Mac app starts with a short PATH, so the folders launchers are usually installed in are added to it.
    public init(environment: [String: String] = ProcessInfo.processInfo.environment, home: String = NSHomeDirectory()) {
        let extra = ["\(home)/.local/bin", "/opt/homebrew/bin", "/usr/local/bin"]
        var environment = environment
        let existing = (environment["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin").split(separator: ":").map(String.init)
        environment["PATH"] = (extra + existing).joined(separator: ":")
        self.environment = environment
    }

    public func run(_ command: String, timeout: Duration) async throws -> LauncherResult {
        let log = FileManager.default.temporaryDirectory.appending(path: "tartelet-launcher-\(UUID().uuidString).log")
        let logPath = log.path(percentEncoded: false)
        let private0600: [FileAttributeKey: Any] = [.posixPermissions: 0o600]
        guard FileManager.default.createFile(atPath: logPath, contents: nil, attributes: private0600) else {
            throw LauncherCommandError.couldNotRun("its output file could not be created")
        }
        defer { try? FileManager.default.removeItem(at: log) }
        let output = try FileHandle(forWritingTo: log)
        let running = RunningCommand(command: command, environment: environment, output: output)
        let watchdog = Task {
            try await Task.sleep(for: timeout)
            running.endForTimeout()
        }
        defer { watchdog.cancel() }
        try await withTaskCancellationHandler {
            try await running.run()
        } onCancel: {
            running.end()
        }
        try? output.close()
        if running.hasTimedOut {
            throw LauncherCommandError.timedOut
        }
        return LauncherResult(exitStatus: running.exitStatus, output: Self.tail(of: log))
    }

    /// The first line (a status command's answer) and the end (a launcher's own explanation), at most the output cap in
    /// all. Decoding replaces a character cut in two instead of dropping everything.
    private static func tail(of file: URL) -> String {
        guard let handle = try? FileHandle(forReadingFrom: file) else {
            return ""
        }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        guard size > UInt64(maximumOutputBytes) else {
            try? handle.seek(toOffset: 0)
            return String(decoding: (try? handle.readToEnd()) ?? Data(), as: UTF8.self)
        }
        try? handle.seek(toOffset: 0)
        let head = (try? handle.read(upToCount: headBytes)) ?? Data()
        let firstLine = head.prefix { $0 != UInt8(ascii: "\n") }
        try? handle.seek(toOffset: size - UInt64(maximumOutputBytes - firstLine.count - 1))
        let tail = (try? handle.readToEnd()) ?? Data()
        return String(decoding: firstLine, as: UTF8.self) + "\n" + String(decoding: tail, as: UTF8.self)
    }
}

private final class RunningCommand: @unchecked Sendable {
    private let process = Process()
    private let lock = NSLock()
    private var timedOut = false

    init(command: String, environment: [String: String], output: FileHandle) {
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", command]
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = output
    }

    var hasTimedOut: Bool {
        lock.withLock { timedOut }
    }

    var exitStatus: Int32 {
        process.terminationStatus
    }

    func run() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            process.terminationHandler = { _ in continuation.resume() }
            do {
                try process.run()
            } catch {
                process.terminationHandler = nil
                continuation.resume(throwing: LauncherCommandError.couldNotRun(error.localizedDescription))
            }
        }
    }

    func endForTimeout() {
        lock.withLock { timedOut = true }
        end()
    }

    /// Ends this command only. Whatever the launcher already started on its own stays as it is.
    func end() {
        if process.isRunning {
            process.terminate()
        }
    }
}

/// Keeps launcher VMs in one JSON file, apart from the Tart references and runner settings.
public struct FileLauncherMachineStore: LauncherMachineStore {
    private let fileURL: URL

    public init(fileURL: URL) {
        self.fileURL = fileURL
    }

    public func load() throws -> [LauncherMachine] {
        guard FileManager.default.fileExists(atPath: fileURL.path(percentEncoded: false)) else {
            return []
        }
        return try JSONDecoder().decode([LauncherMachine].self, from: Data(contentsOf: fileURL))
    }

    public func save(_ machines: [LauncherMachine]) throws {
        let folder = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(machines).write(to: fileURL, options: .atomic)
    }
}
