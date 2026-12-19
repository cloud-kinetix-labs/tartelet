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
        let log = FileManager.default.temporaryDirectory.appending(path: "tartelet-daemon-\(UUID().uuidString).log")
        guard let pid = Self.spawnDaemon(binary: appBinary, log: log, socketPath: socketPath) else {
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
            if kill(pid, 0) != 0 {
                let detail = (try? String(contentsOf: log, encoding: .utf8))?
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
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

    static func spawnDaemon(binary: URL, log: URL, socketPath: String) -> pid_t? {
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
        posix_spawn_file_actions_addopen(&actions, STDOUT_FILENO, log.path, O_WRONLY | O_CREAT | O_TRUNC, 0o600)
        posix_spawn_file_actions_adddup2(&actions, STDOUT_FILENO, STDERR_FILENO)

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
