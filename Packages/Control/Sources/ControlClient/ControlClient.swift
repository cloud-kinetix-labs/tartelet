import ControlProtocol
import Darwin
import Foundation

public struct ControlClientResult: Equatable, Sendable {
    public var exit: Int32
    public var stdout: String
    public var stderr: String
}

/// The `tartelet` command: answers help, schema and version itself and forwards everything else to the app.
/// It never parses a command's flags, so a newer command can still talk to an older app.
public struct ControlClient: Sendable {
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
    /// How often `--wait` re-reads `slots`, and how it waits in between; replaceable so a test runs in milliseconds.
    public var pollInterval: Duration = .seconds(5)
    public var sleep: @Sendable (Duration) -> Void = { duration in
        Thread.sleep(forTimeInterval: Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18)
    }

    public init(socketPath: String, version: Version, timeout: Duration = .seconds(200)) {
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
            )
        )
    }

    public func run(_ argv: [String]) -> ControlClientResult {
        if argv.isEmpty || ["help", "--help", "-h"].contains(argv[0]) {
            return ControlClientResult(exit: 0, stdout: ControlCommands.helpText(for: Array(argv.dropFirst())), stderr: "")
        }
        if argv.contains("--help") || argv.contains("-h") {
            return ControlClientResult(exit: 0, stdout: ControlCommands.helpText(for: argv.filter { $0 != "--help" && $0 != "-h" }), stderr: "")
        }
        switch argv {
        case ["schema"]:
            return output(ControlJSON.line(ControlReply(app: nil, result: ControlCommands.Schema())))
        case ["version"], ["--version"]:
            return versions()
        default:
            return waiting(argv) ?? forward(argv)
        }
    }
}

private extension ControlClient {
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

    func forward(_ argv: [String]) -> ControlClientResult {
        switch exchange(ControlRequest(argv: argv)) {
        case let .reply(data):
            return output(data)
        case let .failure(exit, code, message):
            return failure(exit, code: code, message: message)
        }
    }

    func failure(_ exit: ControlExit, code: String, message: String, reasons: [String]? = nil) -> ControlClientResult {
        let line = ControlJSON.failure(exit, code: code, message: message, reasons: reasons)
        return ControlClientResult(exit: exit.rawValue, stdout: String(bytes: line, encoding: .utf8) ?? "", stderr: message + "\n")
    }

    /// `--wait S` on a slots write: the write is sent without it, then `slots` is re-read until that generation settles.
    /// Each read is its own connection, so a command that is interrupted or loses its session cancels nothing.
    func waiting(_ argv: [String]) -> ControlClientResult? {
        guard let index = argv.firstIndex(of: "--wait"),
              ControlCommands.match(argv)?.command.flags.contains(where: { $0.name == "--wait" }) == true else {
            return nil
        }
        guard argv.filter({ $0 == "--wait" }).count == 1, index + 1 < argv.count, let seconds = Int(argv[index + 1]), seconds >= 0 else {
            return failure(.usage, code: "usage", message: "--wait takes one whole number of seconds, 0 or more, given once")
        }
        var request = argv
        request.removeSubrange(index ... index + 1)
        let deadline = ContinuousClock.now.advanced(by: .seconds(seconds))
        switch exchange(ControlRequest(argv: request)) {
        case let .failure(exit, code, message):
            return failure(exit, code: code, message: message)
        case let .reply(data):
            guard let result = SlotsReply.decode(data), !result.dryRun, let generation = result.plan?.generation else {
                return output(data)
            }
            return settle(generation, reply: data, result: result, deadline: deadline, seconds: seconds)
        }
    }

    func settle(_ generation: Int, reply: Data, result: SlotsResult, deadline: ContinuousClock.Instant, seconds: Int) -> ControlClientResult {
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
            reasons: steps
        )
    }

    func output(_ line: Data) -> ControlClientResult {
        let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any]
        guard let exit = object?["exit"] as? Int, let code = Int32(exactly: exit), let text = String(bytes: line, encoding: .utf8) else {
            return failure(.internalError, code: "internal", message: "The app's reply could not be read")
        }
        let message = (object?["error"] as? [String: Any])?["message"] as? String
        return ControlClientResult(exit: code, stdout: text, stderr: message.map { $0 + "\n" } ?? "")
    }

    func exchange(_ request: ControlRequest) -> Exchange {
        let fd = UnixSocket.make()
        guard fd >= 0 else {
            return .failure(.internalError, code: "internal", message: "No socket could be created: \(String(cString: strerror(errno)))")
        }
        defer { close(fd) }
        if let error = UnixSocket.connect(fd, to: socketPath) {
            return unreachable(error)
        }
        // The socket may sit in a folder others can write to, where another user could have bound the path first.
        guard peerUID(fd) == getuid() else {
            return .failure(.forbidden, code: "forbidden", message: "The control socket at \(socketPath) is served by another user, so nothing was sent to it")
        }
        // A refused connection is answered and closed before the request is read, so a failed write still reads the answer.
        let sent = UnixSocket.writeAll(fd, ControlJSON.line(request))
        let deadline = ContinuousClock.now.advanced(by: timeout)
        switch UnixSocket.read(fd, until: deadline, limit: 64 << 20) {
        case let .complete(data) where !data.isEmpty:
            return .reply(data)
        case .complete where !sent:
            return .failure(.notRunning, code: "not-running", message: "The app closed the connection before reading the command")
        case .complete:
            return .failure(.internalError, code: "internal", message: "The app closed the connection without answering")
        case .timedOut:
            return .failure(.timedOut, code: "timed-out", message: """
            Tartelet did not answer within \(timeout.components.seconds) s. It is most likely waiting on a macOS prompt on its screen: \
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

/// The fields of a `slots` answer that `--wait` reads.
struct SlotsReply: Decodable {
    var ok: Bool
    var result: SlotsResult?

    static func decode(_ data: Data) -> SlotsResult? {
        (try? JSONDecoder().decode(Self.self, from: data)).flatMap { $0.ok ? $0.result : nil }
    }
}

struct SlotsResult: Decodable {
    var plan: SlotsPlan?
    var state: String?
    var steps: [SlotsStep]?
    var blocked: [SlotsBlock]?
    var dryRun: Bool

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        plan = try container.decodeIfPresent(SlotsPlan.self, forKey: .plan)
        state = try container.decodeIfPresent(String.self, forKey: .state)
        steps = try container.decodeIfPresent([SlotsStep].self, forKey: .steps)
        blocked = try container.decodeIfPresent([SlotsBlock].self, forKey: .blocked)
        dryRun = try container.decodeIfPresent(Bool.self, forKey: .dryRun) ?? false
    }

    enum CodingKeys: String, CodingKey {
        case plan
        case state
        case steps
        case blocked
        case dryRun
    }
}

struct SlotsPlan: Decodable {
    var generation: Int
}

struct SlotsStep: Decodable {
    var action: String
    var vm: String?
    var detail: String?
}

struct SlotsBlock: Decodable {
    var code: String
    var message: String
}
