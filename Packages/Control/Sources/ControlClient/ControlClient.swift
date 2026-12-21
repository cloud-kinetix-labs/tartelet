import ControlProtocol
import Darwin
import Foundation

public struct ControlClientResult: Equatable, Sendable {
    public var exit: Int32
    public var stdout: String
    public var stderr: String
}

/// The `tartelet` command: answers help, schema, version, completion and mcp serve itself and forwards everything else to the app.
/// It never parses a command's flags, so a newer command can still talk to an older app. `vm exec` and `analytics report`
/// carry standard input with the request, and `--host` runs the command on another Mac.
public struct ControlClient: Sendable {
    enum TopLevelFlag: String, CaseIterable {
        case version = "--version"
        case help = "--help"
        case shortHelp = "-h"

        static func isHelp(_ word: String) -> Bool {
            word == help.rawValue || word == shortHelp.rawValue
        }
    }

    public struct Version: Encodable, Equatable, Sendable {
        public var version: String
        public var build: String

        public init(version: String, build: String) {
            self.version = version
            self.build = build
        }
    }

    public var socketPath: String
    public var version: Version
    public var timeout: Duration
    /// Replaceable so a test can present a socket that another user's process serves.
    public var peerUID: @Sendable (Int32) -> uid_t? = UnixSocket.peerUID
    /// How often `--wait` re-reads `slots` or a pool command, and how it waits in between; replaceable so a test runs in milliseconds.
    public var pollInterval: Duration = .seconds(5)
    public var sleep: @Sendable (Duration) -> Void = { duration in
        Thread.sleep(forTimeInterval: Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18)
    }
    /// The Macs `--host` may name: `{"hosts": {"name": {"ssh": "user@host", "tartelet": "how it runs there"}}}`.
    public var hostsFile = FileManager.default.homeDirectoryForCurrentUser.appending(path: ".config/tartelet/hosts.json")
    public var sshExecutable = "/usr/bin/ssh"
    /// A request's standard input: nil when there is none to pass on, as for a terminal or an agent's socket.
    public var standardInput: @Sendable () throws -> Data? = ControlClient.pipedStandardInput

    public init(socketPath: String, version: Version, timeout: Duration = ControlClient.defaultTimeout) {
        self.socketPath = socketPath
        self.version = version
        self.timeout = timeout
    }

    /// The socket and version of the app this command ships in, found through its own path even when reached by a symlink.
    public init(environment: [String: String] = ProcessInfo.processInfo.environment, executableURL: URL? = Bundle.main.executableURL) {
        let app = executableURL.flatMap(Self.enclosingApp)
        let info = app.flatMap { Bundle(url: $0)?.infoDictionary } ?? [:]
        let bundleIdentifier = info["CFBundleIdentifier"] as? String ?? ControlSocket.defaultBundleIdentifier
        self.init(
            socketPath: environment[ControlSocket.environmentKey].flatMap { $0.isEmpty ? nil : $0 }
                ?? ControlSocket.path(bundleIdentifier: bundleIdentifier),
            version: Version(
                version: info["CFBundleShortVersionString"] as? String ?? "unknown",
                build: info["CFBundleVersion"] as? String ?? "unknown"
            ),
            timeout: Self.timeout(from: environment)
        )
    }

    /// Seconds the command waits for the app. `TARTELET_CONTROL_TIMEOUT` overrides the default, for tests and for a
    /// harness that must not sit on the two-hundred-second production wait.
    public static let timeoutEnvironmentKey = "TARTELET_CONTROL_TIMEOUT"
    public static let defaultTimeout: Duration = .seconds(200)

    static func timeout(from environment: [String: String]) -> Duration {
        guard let raw = environment[timeoutEnvironmentKey], let seconds = Int(raw), seconds > 0 else {
            return defaultTimeout
        }
        return .seconds(seconds)
    }

    /// Runs the command. On a terminal the listings that name where work runs print tables; `--json` keeps the JSON there and
    /// `--text` prints the tables to a pipe. Help is never a table.
    public func run(_ argv: [String], terminal: Bool = false) -> ControlClientResult {
        let own = argv.prefix(while: { $0 != "--" })
        var bare = argv.filter { $0 != "--json" && $0 != "--text" }
        if let index = bare.firstIndex(of: "--host"), index + 1 < bare.count {
            bare.removeSubrange(index ... index + 1)
        }
        let words = ControlCommands.match(bare)?.command.words
        let asksForHelp = own.contains(where: TopLevelFlag.isHelp)
        let tabled = !asksForHelp && (words.map { ControlText.supports($0) } ?? false)
        let wantsJSON = tabled && own.contains("--json")
        let wantsText = tabled && own.contains("--text")
        let command = tabled ? argv.enumerated().filter { index, word in
            !((word == "--json" || word == "--text") && index < own.count)
        }.map(\.element) : argv
        let result = execute(command)
        guard tabled, wantsText || (terminal && !wantsJSON), result.exit == 0, let words,
              let text = ControlText.render(words: words, stdout: result.stdout) else {
            return result
        }
        return ControlClientResult(exit: result.exit, stdout: text, stderr: result.stderr)
    }

    func execute(_ argv: [String]) -> ControlClientResult {
        if argv.isEmpty || argv[0] == "help" || TopLevelFlag.isHelp(argv[0]) {
            return help(for: Array(argv.dropFirst()), exact: argv.first == "help")
        }
        // After `--` a `--help` is a command's own argument, as in `vm exec qa-1 -- git --help`.
        let own = Array(argv.prefix(while: { $0 != "--" }))
        if own.contains(where: TopLevelFlag.isHelp) {
            return help(for: own.filter { !TopLevelFlag.isHelp($0) })
        }
        switch argv {
        case ["schema"]:
            return output(ControlJSON.line(ControlReply(app: nil, result: ControlCommands.Schema())))
        case ["version"], [TopLevelFlag.version.rawValue]:
            return versions()
        case let words where words.starts(with: ["mcp", "serve"]):
            return failure(
                .usage, code: "usage",
                message: "mcp serve takes no arguments and speaks MCP on stdin and stdout. Usage: tartelet mcp serve"
            )
        default:
            if argv.first == "completion" {
                return completion(argv)
            }
            if argv.starts(with: ["daemon", "start"]) {
                return startDaemon(argv)
            }
            if let host = Self.host(in: argv) {
                return remote(argv, host: host)
            }
            if argv.starts(with: ["daemon", "stop"]) {
                return waitUntilDaemonStops(waiting(argv) ?? forward(argv))
            }
            if argv.first == "events" {
                return streamEvents(argv)
            }
            return waiting(argv) ?? forward(argv)
        }
    }

    private func help(for argv: [String], exact: Bool = false) -> ControlClientResult {
        // Validate quoted topics and flags without changing the tokens used to render help.
        let words = argv.prefix { $0 != "--" }
            .filter { TopLevelFlag(rawValue: $0) == nil }
            .flatMap { $0.components(separatedBy: " ") }
        guard Self.isHelpTopic(words, exact: exact) else {
            return failure(.usage, code: "usage", message: "Unknown command. Run `tartelet help` for the list.")
        }
        return output(ControlJSON.line(ControlReply(app: nil, result: ControlHelp(argv: argv))))
    }

    private static func isHelpTopic(_ words: [String], exact: Bool) -> Bool {
        if words.isEmpty || ControlCommands.all.contains(where: { $0.words.starts(with: words) }) {
            return true
        }
        guard !exact, let (command, arguments) = ControlCommands.match(words) else {
            return false
        }
        // A help flag can follow arguments. A bare word after a group must name a subcommand.
        return arguments.first?.hasPrefix("-") == true || !ControlCommands.all.contains { other in
            other.words.count > command.words.count && other.words.starts(with: command.words)
        }
    }
}

extension ControlClient {
    enum Exchange {
        case reply(Data)
        case failure(ControlExit, code: String, message: String)
    }

    struct Versions: Encodable {
        var cli: Version
        var `protocol`: Int
        var app: ControlAppInfo?
        var appProblem: String?
    }

    func versions() -> ControlClientResult {
        var result = Versions(cli: version, protocol: ControlRequest.currentProtocol)
        switch exchange(ControlRequest(argv: ["version"])) {
        case let .reply(data):
            let reply = try? JSONDecoder().decode(AppOnly.self, from: data)
            result.app = reply?.app
            result.appProblem = reply?.error?.message
        case let .failure(_, _, message):
            result.appProblem = message
        }
        return output(ControlJSON.line(ControlReply(app: result.app, result: result)))
    }

    struct AppOnly: Decodable {
        var app: ControlAppInfo?
        var error: ControlFailure?
    }

    /// `events` writes NDJSON until the app closes the stream. A failure before the stream starts is the usual envelope.
    func streamEvents(_ argv: [String]) -> ControlClientResult {
        let fd = UnixSocket.make()
        guard fd >= 0 else {
            return failure(.internalError, code: "internal", message: "No socket could be created: \(String(cString: strerror(errno)))")
        }
        defer { close(fd) }
        if let error = UnixSocket.connect(fd, to: socketPath) {
            switch unreachable(error) {
            case let .failure(exit, code, message):
                return failure(exit, code: code, message: message)
            case .reply:
                return failure(.internalError, code: "internal", message: "The app could not be reached")
            }
        }
        guard trustedServer(fd) else {
            return failure(.forbidden, code: "forbidden", message: "The control socket at \(socketPath) is served by another user, so nothing was sent to it")
        }
        _ = UnixSocket.writeAll(fd, ControlJSON.line(ControlRequest(argv: argv)))
        var pending = Data()
        var sawLine = false

        func takeLines(final: Bool) -> ControlClientResult? {
            while let index = pending.firstIndex(of: UInt8(ascii: "\n")) {
                let line = pending.subdata(in: pending.startIndex ..< index)
                pending.removeSubrange(pending.startIndex ... index)
                if line.isEmpty {
                    continue
                }
                if !sawLine, let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                   object["ok"] as? Bool == false, object["exit"] is Int {
                    return output(line + Data("\n".utf8))
                }
                sawLine = true
                FileHandle.standardOutput.write(line + Data("\n".utf8))
            }
            if final, !pending.isEmpty {
                let line = pending
                pending.removeAll()
                if !sawLine, let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                   object["ok"] as? Bool == false, object["exit"] is Int {
                    return output(line + Data("\n".utf8))
                }
                FileHandle.standardOutput.write(line + Data("\n".utf8))
            }
            return nil
        }

        while true {
            switch UnixSocket.read(
                fd, until: .now.advanced(by: .seconds(3_600)), limit: 64 << 20, stop: { $0.contains(UInt8(ascii: "\n")) }
            ) {
            case let .complete(data):
                pending.append(data)
                let ended = !data.contains(UInt8(ascii: "\n"))
                if let result = takeLines(final: ended) {
                    return result
                }
                if ended {
                    return ControlClientResult(exit: 0, stdout: "", stderr: "")
                }
            case let .timedOut(data):
                pending.append(data)
                if let result = takeLines(final: false) {
                    return result
                }
            case .tooLarge:
                return failure(.internalError, code: "internal", message: "The app's reply was too large")
            case let .failed(error):
                return failure(.internalError, code: "internal", message: "Reading the app's reply failed: \(String(cString: strerror(error)))")
            }
        }
    }

    func forward(_ argv: [String]) -> ControlClientResult {
        let argv = resolvedCopyFileArgv(argv)
        var limit = timeout
        var input: (() throws -> Data?)?
        if let invocation = try? ControlCommands.parse(argv) {
            if invocation.command.words == ["vm", "exec"] {
                // The app ends the command at --timeout; a minute more covers its start and the reply.
                limit = max(timeout, .seconds(Int64((invocation.counts["--timeout"] ?? ControlCommands.defaultExecTimeout) + 60)))
                input = standardInput
            } else if invocation.command.words == ["vm", "copy-file"] {
                // A copy can outlast the default wait; the app itself gives up after ten minutes.
                limit = max(timeout, .seconds(600))
            } else if invocation.command.words == ["vm", "ip"], let wait = invocation.counts["--wait"] {
                limit = max(timeout, .seconds(Int64(wait + 60)))
            } else if invocation.command.words == ["vm", "wait"] {
                let wait = invocation.counts["--timeout"] ?? ControlCommands.defaultWaitTimeout
                limit = max(timeout, .seconds(Int64(wait + 60)))
            } else if invocation.command.words == ["analytics", "report"] {
                input = standardInput
            } else if invocation.command.words == ["history", "import"], let wait = invocation.counts["--wait"] {
                limit = max(timeout, .seconds(Int64(wait + 60)))
            } else if invocation.command.words == ["auth", "set"] {
                if let resolved = authSecret(invocation) {
                    switch resolved {
                    case let .failure(result):
                        return result
                    case let .input(read):
                        input = read
                    }
                }
            }
        }
        switch exchange(ControlRequest(argv: argv), timeout: limit, input: input) {
        case let .reply(data):
            return output(data)
        case let .failure(exit, code, message):
            return failure(exit, code: code, message: message)
        }
    }

    /// Host paths are resolved against this process's working directory, so a relative path names the caller's file
    /// rather than a file beside the app.
    func resolvedCopyFileArgv(_ argv: [String]) -> [String] {
        if let index = argv.firstIndex(of: "--project"), index + 1 < argv.count, !argv[index + 1].hasPrefix("--"),
           ControlCommands.match(argv)?.command.words.first == "layout" {
            var resolved = argv
            resolved[index + 1] = Self.absoluteHostPath(argv[index + 1])
            return resolved
        }
        guard let invocation = try? ControlCommands.parse(argv), invocation.command.words == ["vm", "copy-file"] else {
            return argv
        }
        var resolved = argv
        if let index = resolved.firstIndex(of: "--to-guest"), index + 1 < resolved.count {
            resolved[index + 1] = Self.absoluteHostPath(resolved[index + 1])
        }
        if invocation.strings["--from-guest"] != nil, let path = invocation.arguments.last {
            // The host path is the positional one: when it reads the same as the guest path, the flag's value comes later.
            let host = resolved.indices.last { $0 > 0 && resolved[$0] == path && resolved[$0 - 1] != "--from-guest" }
            if let host {
                resolved[host] = Self.absoluteHostPath(path)
            }
        }
        return resolved
    }

    static func absoluteHostPath(_ path: String) -> String {
        if path.hasPrefix("/") {
            return URL(fileURLWithPath: path).standardizedFileURL.path
        }
        return URL(
            fileURLWithPath: path, relativeTo: URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        ).standardizedFileURL.path
    }

    /// `--wait S` on a slots write or a pool command: the write is sent without it, then the command waits until the
    /// requested state is reached. Each read is its own connection, so a command that is interrupted or loses its session
    /// cancels nothing.
    func waiting(_ argv: [String]) -> ControlClientResult? {
        guard let index = argv.firstIndex(of: "--wait"),
              let words = ControlCommands.match(argv)?.command.words,
              words.first == "slots" || words.first == "pool",
              ControlCommands.match(argv)?.command.flags.contains(where: { $0.name == "--wait" }) == true else {
            return nil
        }
        guard argv.filter({ $0 == "--wait" }).count == 1, index + 1 < argv.count, let seconds = Int(argv[index + 1]), seconds >= 0 else {
            return failure(.usage, code: "usage", message: "--wait takes one whole number of seconds, 0 or more, given once")
        }
        var request = argv
        request.removeSubrange(index ... index + 1)
        let deadline = ContinuousClock.now.advanced(by: .seconds(seconds))
        if ControlCommands.match(argv)?.command.words.first == "pool" {
            return poolSettle(request, deadline: deadline, seconds: seconds)
        }
        switch exchange(ControlRequest(argv: request)) {
        case let .failure(exit, code, message):
            return failure(exit, code: code, message: message)
        case let .reply(data):
            guard let result = SlotsReply.decode(data), !result.dryRun, let generation = result.plan?.generation else {
                return output(data)
            }
            return settle(generation, reply: data, result: result, deadline: deadline, seconds: seconds, id: result.id)
        }
    }

    /// `--wait S` on a pool command: the write is sent without it, then the same write is repeated until the requested
    /// state is reached. Repeating start, stop or drain is a no-op once that state is in force.
    func poolSettle(_ request: [String], deadline: ContinuousClock.Instant, seconds: Int) -> ControlClientResult {
        let action = request.dropFirst().first ?? ""
        let wanted = action == "start" ? "started" : "stopped"
        var reply: Data
        switch exchange(ControlRequest(argv: request)) {
        case let .failure(exit, code, message):
            return failure(exit, code: code, message: message)
        case let .reply(data):
            reply = data
        }
        if !PoolReply.succeeded(reply) {
            return output(reply)
        }
        while PoolReply.state(reply) != wanted {
            let remaining = ContinuousClock.now.duration(to: deadline)
            guard remaining > .zero else {
                break
            }
            sleep(min(pollInterval, remaining))
            switch exchange(ControlRequest(argv: request)) {
            case let .failure(exit, code, message):
                return failure(exit, code: code, message: message)
            case let .reply(data):
                reply = data
            }
            if !PoolReply.succeeded(reply) {
                return output(reply)
            }
        }
        if PoolReply.state(reply) == wanted {
            return output(reply)
        }
        let state = PoolReply.state(reply) ?? "unknown"
        return failure(
            .pending, code: "stillPending",
            message: "The pool is still \(state) after \(seconds) s. The app goes on with the change; "
                + "`tartelet status` shows each pool.",
            reasons: ["pool \(action) is still being carried out"],
            id: PoolReply.id(reply)
        )
    }

    func settle(
        _ generation: Int, reply: Data, result: SlotsResult, deadline: ContinuousClock.Instant, seconds: Int, id: String?
    ) -> ControlClientResult {
        var (reply, result) = (reply, result)
        while result.state != "settled" {
            let remaining = ContinuousClock.now.duration(to: deadline)
            guard remaining > .zero else {
                break
            }
            sleep(min(pollInterval, remaining))
            switch exchange(ControlRequest(argv: ["slots"])) {
            case let .failure(exit, code, message):
                return failure(exit, code: code, message: message)
            case let .reply(data):
                guard let next = SlotsReply.decode(data) else {
                    return output(data)
                }
                guard next.plan?.generation == generation else {
                    let newer = next.plan.map { "generation \($0.generation)" } ?? "no plan"
                    return failure(.refused, code: "replaced", message: "Generation \(generation) was replaced by \(newer) before it settled.")
                }
                (reply, result) = (data, next)
            }
        }
        if result.state == "settled" {
            return output(reply)
        }
        let steps = (result.steps ?? []).map { step in
            ([step.action, step.vm].compactMap { $0 }.joined(separator: " ") + (step.detail.map { ": " + $0 } ?? ""))
        }
        if let block = result.blocked?.first {
            return failure(
                .refused, code: block.code, message: "Generation \(generation) is blocked: \(block.message)",
                reasons: (result.blocked ?? []).map(\.message) + steps
            )
        }
        return failure(
            .pending, code: "stillPending",
            message: "Generation \(generation) is still being carried out after \(seconds) s. The app goes on with it; "
                + "`tartelet slots` shows what is left.",
            reasons: steps,
            id: id ?? result.id
        )
    }

    /// `input` is read only once an app is there to take it, so a closed app leaves a pipe unread.
    func exchange(_ request: ControlRequest, timeout: Duration? = nil, input: (() throws -> Data?)? = nil) -> Exchange {
        let fd = UnixSocket.make()
        guard fd >= 0 else {
            return .failure(.internalError, code: "internal", message: "No socket could be created: \(String(cString: strerror(errno)))")
        }
        defer { close(fd) }
        if let error = UnixSocket.connect(fd, to: socketPath) {
            return unreachable(error)
        }
        // The owner talks only to a server running as the owner. Another local user may talk to the owner's socket,
        // and only when that socket file is owned by the process that accepted the connection.
        guard trustedServer(fd) else {
            return .failure(.forbidden, code: "forbidden", message: "The control socket at \(socketPath) is served by another user, so nothing was sent to it")
        }
        var request = request
        switch carried(input) {
        case let .input(data?):
            request.readsStandardInput = true
            request.standardInput = data
        case .input:
            break
        case let .refused(failure):
            return failure
        }
        // A refused connection is answered and closed before the request is read, so a failed write still reads the answer.
        let sent = UnixSocket.writeAll(fd, ControlJSON.line(request))
        if request.readsStandardInput {
            // The app runs the request once it has read to the end of the input, which only this closing of the sending side says.
            _ = UnixSocket.writeAll(fd, request.standardInput)
            _ = shutdown(fd, SHUT_WR) == 0
        }
        let limit = timeout ?? self.timeout
        let deadline = ContinuousClock.now.advanced(by: limit)
        switch UnixSocket.read(fd, until: deadline, limit: 64 << 20) {
        case let .complete(data) where !data.isEmpty:
            return .reply(data)
        case .complete where !sent:
            return .failure(.notRunning, code: "not-running", message: "The app closed the connection before reading the command")
        case .complete:
            return .failure(.internalError, code: "internal", message: "The app closed the connection without answering")
        case .timedOut:
            return .failure(.timedOut, code: "timed-out", message: """
            Tartelet did not answer within \(limit.components.seconds) s. It is most likely waiting on a macOS prompt on its screen: \
            a Keychain access request (status reads the Keychain) or a Files & Folders permission for a Tart library. \
            Unlock the Mac and answer the prompt. The app goes on with the request, so it may still complete: \
            check the app's state before running the command again.
            """)
        case .tooLarge:
            return .failure(.internalError, code: "internal", message: "The app's reply was too large")
        case let .failed(error):
            return .failure(.internalError, code: "internal", message: "Reading the app's reply failed: \(String(cString: strerror(error)))")
        }
    }

    /// The input read for a request, which is nil when there is none; too much of it is refused here, unsent.
    fileprivate func carried(_ input: (() throws -> Data?)?) -> Carried {
        do {
            guard let data = try input?(), !data.isEmpty else {
                return .input(nil)
            }
            guard data.count <= ControlRequest.maximumStandardInputBytes else {
                return .refused(.failure(
                    .refused, code: "stdinTooLarge",
                    message: "The command's standard input is larger than \(ControlRequest.maximumStandardInputBytes) bytes, so it was not passed on"
                ))
            }
            return .input(data)
        } catch {
            return .refused(.failure(
                .internalError, code: "internal",
                message: "The command's standard input could not be read: \(error.localizedDescription)"
            ))
        }
    }

    func trustedServer(_ fd: Int32) -> Bool {
        guard let peer = peerUID(fd) else {
            return false
        }
        var status = stat()
        guard lstat(socketPath, &status) == 0 else {
            return false
        }
        if status.st_uid == getuid() {
            return peer == getuid()
        }
        return peer == status.st_uid
    }

    func unreachable(_ error: Int32) -> Exchange {
        switch error {
        case ENOENT, ECONNREFUSED:
            .failure(.notRunning, code: "not-running", message: """
            Tartelet is not running, or is too old to answer: nothing listens at \(socketPath). \
            Start the app; this command never launches it.
            """)
        case EACCES, EPERM:
            .failure(.forbidden, code: "forbidden", message: "The control socket at \(socketPath) belongs to another user")
        default:
            .failure(.notRunning, code: "not-running", message: "The app could not be reached at \(socketPath): \(String(cString: strerror(error)))")
        }
    }

    static func enclosingApp(of executable: URL) -> URL? {
        var url = executable.resolvingSymlinksInPath()
        while url.pathComponents.count > 1 {
            url.deleteLastPathComponent()
            if url.pathExtension == "app" {
                return url
            }
        }
        return nil
    }
}

extension ControlClient {
    func failure(
        _ exit: ControlExit, code: String, message: String, reasons: [String]? = nil, id: String? = nil
    ) -> ControlClientResult {
        let line = ControlJSON.failure(exit, code: code, message: message, reasons: reasons, id: id)
        return ControlClientResult(exit: exit.rawValue, stdout: String(bytes: line, encoding: .utf8) ?? "", stderr: message + "\n")
    }

    func output(_ line: Data) -> ControlClientResult {
        let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any]
        guard let exit = object?["exit"] as? Int, let code = Int32(exactly: exit), let text = String(bytes: line, encoding: .utf8) else {
            return failure(.internalError, code: "internal", message: "The app's reply could not be read")
        }
        let message = (object?["error"] as? [String: Any])?["message"] as? String
        return ControlClientResult(exit: code, stdout: text, stderr: message.map { $0 + "\n" } ?? "")
    }
}

private enum Carried {
    case input(Data?)
    case refused(ControlClient.Exchange)
}

enum AuthSecretSource {
    case input(() throws -> Data?)
    case failure(ControlClientResult)
}
