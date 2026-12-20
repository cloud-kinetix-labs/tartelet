import ControlProtocol
import Darwin
import Foundation

extension ControlClient {
    /// `daemon start` is answered here: it launches Tartelet.app `--daemon` and waits until the socket answers.
    func startDaemon(_ argv: [String]) -> ControlClientResult {
        do {
            _ = try ControlCommands.parse(argv)
        } catch let error as ControlUsageError {
            return failure(.usage, code: "usage", message: error.message)
        } catch {
            return failure(.internalError, code: "internal", message: error.localizedDescription)
        }
        if let owner = answeringProcess() {
            return failure(
                .refused, code: "alreadyRunning",
                message: "The \(owner) already owns the control socket at \(socketPath). It was left running."
            )
        }
        guard let appBinary = Self.appBinary(from: Bundle.main.executableURL) else {
            return failure(
                .refused, code: "missingApp",
                message: "This command is not inside Tartelet.app, so the headless daemon cannot be started."
            )
        }
        // Keep startup diagnostics readable without leaving a named file if either process is killed.
        guard let log = tmpfile() else {
            return failure(.refused, code: "launchFailed", message: "Cannot open the daemon startup log.")
        }
        defer { fclose(log) }
        guard let pid = Self.spawnDaemon(binary: appBinary, log: fileno(log), socketPath: socketPath) else {
            return failure(.refused, code: "launchFailed", message: "The headless daemon could not be launched from \(appBinary.path).")
        }
        let deadline = ContinuousClock.now.advanced(by: .seconds(20))
        while ContinuousClock.now < deadline {
            if let owner = answeringProcess() {
                if owner == "daemon" {
                    let status = statusPID() ?? Int(pid)
                    return output(ControlJSON.line(ControlReply(
                        app: nil, result: DaemonStartProjection(answeringProcess: "daemon", pid: status)
                    )))
                }
                kill(pid, SIGTERM)
                return failure(
                    .refused, code: "alreadyRunning",
                    message: "The \(owner) already owns the control socket at \(socketPath). It was left running."
                )
            }
            // A child that exited before opening the socket still answers kill(pid, 0) until reaped.
            let waited = waitpid(pid, nil, WNOHANG)
            if waited == pid || (waited == -1 && errno == ECHILD) {
                let detail = Self.startupLog(fileno(log))
                let suffix = detail.isEmpty ? "" : " \(detail)"
                return failure(
                    .refused, code: "launchFailed",
                    message: "The headless daemon exited before it served the control socket.\(suffix)"
                )
            }
            Thread.sleep(forTimeInterval: 0.05)
        }
        kill(pid, SIGTERM)
        return failure(
            .refused, code: "launchFailed",
            message: "The headless daemon did not serve the control socket at \(socketPath) within 20 s."
        )
    }

    private static func startupLog(_ descriptor: Int32) -> String {
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: false)
        do {
            try handle.seek(toOffset: 0)
            let data = try handle.readToEnd() ?? Data()
            return String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        } catch {
            return ""
        }
    }

    /// After a successful `daemon stop`, wait until the socket is gone so the next command sees 69.
    func waitUntilDaemonStops(_ reply: ControlClientResult) -> ControlClientResult {
        guard reply.exit == 0 else {
            return reply
        }
        let deadline = ContinuousClock.now.advanced(by: .seconds(20))
        while ContinuousClock.now < deadline {
            if answeringProcess() == nil {
                return reply
            }
            Thread.sleep(forTimeInterval: 0.05)
        }
        return reply
    }

    private func answeringProcess() -> String? {
        switch exchange(ControlRequest(argv: ["status"]), timeout: .seconds(2)) {
        case let .reply(data):
            let object = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
            let result = object["result"] as? [String: Any]
            return result?["answeringProcess"] as? String ?? "menuBar"
        case .failure:
            return nil
        }
    }

    private func statusPID() -> Int? {
        switch exchange(ControlRequest(argv: ["status"]), timeout: .seconds(2)) {
        case let .reply(data):
            let object = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
            return (object["app"] as? [String: Any])?["pid"] as? Int
        case .failure:
            return nil
        }
    }

    static func appBinary(from executable: URL?) -> URL? {
        guard let executable, let app = enclosingApp(of: executable) else {
            return nil
        }
        let binary = app.appending(path: "Contents/MacOS/Tartelet")
        return FileManager.default.isExecutableFile(atPath: binary.path) ? binary : nil
    }

    static func spawnDaemon(binary: URL, log: Int32, socketPath: String) -> pid_t? {
        var environment = ProcessInfo.processInfo.environment
        environment[ControlSocket.environmentKey] = socketPath
        var pid: pid_t = 0
        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSID))

        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_adddup2(&actions, log, STDOUT_FILENO)
        posix_spawn_file_actions_adddup2(&actions, STDOUT_FILENO, STDERR_FILENO)
        if log > STDERR_FILENO {
            posix_spawn_file_actions_addclose(&actions, log)
        }

        let argvStrings = [binary.path, "--daemon"]
        var argv = argvStrings.map { strdup($0) } + [nil]
        var env = environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer {
            argv.compactMap { $0 }.forEach { free($0) }
            env.compactMap { $0 }.forEach { free($0) }
        }
        let spawned = posix_spawn(&pid, binary.path, &actions, &attributes, &argv, &env)
        return spawned == 0 ? pid : nil
    }
}

private struct DaemonStartProjection: Encodable {
    var answeringProcess: String
    var pid: Int
}
