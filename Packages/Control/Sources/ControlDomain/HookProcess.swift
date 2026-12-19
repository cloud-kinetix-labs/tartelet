import Darwin
import Foundation

/// Runs one hook command on the host, with a time limit and a process group so children stop too.
enum HookProcess {
    struct Outcome {
        var exit: Int32
        var output: String
        var durationMs: Int
        var timedOut: Bool
    }

    static let outputLimit = 8 << 10

    static func run(command: String, environment: [String: String], timeout: TimeInterval) async -> Outcome {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(returning: runSync(command: command, environment: environment, timeout: timeout))
            }
        }
    }

    private static func runSync(command: String, environment: [String: String], timeout: TimeInterval) -> Outcome {
        let started = Date()
        let log = FileManager.default.temporaryDirectory.appending(path: "tartelet-hook-\(UUID().uuidString).log")
        let logPath = log.path(percentEncoded: false)
        FileManager.default.createFile(atPath: logPath, contents: nil, attributes: [.posixPermissions: 0o600])
        defer { try? FileManager.default.removeItem(at: log) }

        var pid: pid_t = 0
        guard spawn(command: command, environment: environment, logPath: logPath, pid: &pid) else {
            return Outcome(exit: 127, output: "The hook command could not be started.", durationMs: elapsedMs(since: started), timedOut: false)
        }

        let deadline = Date().addingTimeInterval(timeout)
        var status: Int32 = 0
        var timedOut = false
        while true {
            let waited = waitpid(pid, &status, WNOHANG)
            if waited == pid {
                break
            }
            if waited < 0, errno != EINTR {
                stop(pid: pid)
                return Outcome(
                    exit: 127, output: "The hook command's exit status could not be read.",
                    durationMs: elapsedMs(since: started), timedOut: false
                )
            }
            if Date() >= deadline {
                timedOut = true
                stop(pid: pid)
                _ = waitpid(pid, &status, 0)
                break
            }
            Thread.sleep(forTimeInterval: 0.02)
        }
        let text = readOutput(log)
        let exit: Int32 = timedOut ? 124 : exitCode(status)
        return Outcome(exit: exit, output: text, durationMs: elapsedMs(since: started), timedOut: timedOut)
    }

    /// Starts `/bin/sh -c` as its own process group, with a closed descriptor table besides the log.
    private static func spawn(command: String, environment: [String: String], logPath: String, pid: inout pid_t) -> Bool {
        var actions: posix_spawn_file_actions_t?
        var attributes: posix_spawnattr_t?
        guard posix_spawn_file_actions_init(&actions) == 0, posix_spawnattr_init(&attributes) == 0 else {
            return false
        }
        defer {
            posix_spawn_file_actions_destroy(&actions)
            posix_spawnattr_destroy(&attributes)
        }
        posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_addopen(&actions, STDOUT_FILENO, logPath, O_WRONLY, 0)
        posix_spawn_file_actions_adddup2(&actions, STDOUT_FILENO, STDERR_FILENO)
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT))
        posix_spawnattr_setpgroup(&attributes, 0)

        let arguments = ["/bin/sh", "-c", command]
        let environmentPairs = environment.map { "\($0.key)=\($0.value)" }
        return withCStrings(arguments) { argv in
            withCStrings(environmentPairs) { envp in
                posix_spawn(&pid, "/bin/sh", &actions, &attributes, argv, envp) == 0
            }
        }
    }

    private static func stop(pid: pid_t) {
        signalGroup(pid, SIGTERM)
        Thread.sleep(forTimeInterval: 0.1)
        if kill(pid, 0) == 0 {
            signalGroup(pid, SIGKILL)
        }
    }

    /// Signals the hook's process group only when this process leads it, so a failed spawn flag cannot hit the app.
    private static func signalGroup(_ pid: pid_t, _ signal: Int32) {
        guard pid > 0, getpgid(pid) == pid else {
            if pid > 0 {
                kill(pid, signal)
            }
            return
        }
        _ = kill(-pid, signal)
    }

    private static func exitCode(_ status: Int32) -> Int32 {
        if (status & 0x7f) == 0 {
            return (status >> 8) & 0xff
        }
        if (status & 0x7f) != 0x7f {
            return 128 + (status & 0x7f)
        }
        return 1
    }

    private static func readOutput(_ url: URL) -> String {
        guard let handle = try? FileHandle(forReadingFrom: url) else {
            return ""
        }
        defer { try? handle.close() }
        let data = (try? handle.readToEnd()) ?? Data()
        let clipped = data.count > outputLimit ? data.suffix(outputLimit) : data
        return String(bytes: clipped, encoding: .utf8) ?? ""
    }

    private static func elapsedMs(since started: Date) -> Int {
        max(0, Int((Date().timeIntervalSince(started) * 1_000).rounded()))
    }

    private static func withCStrings<Result>(
        _ strings: [String], _ body: (UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>) -> Result
    ) -> Result {
        var pointers = strings.map { strdup($0) }
        pointers.append(nil)
        defer {
            for pointer in pointers {
                free(pointer)
            }
        }
        return pointers.withUnsafeMutableBufferPointer { buffer in
            body(buffer.baseAddress!)
        }
    }
}
