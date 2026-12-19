import Foundation

/// One JSON line from the command to the app. The app answers with one JSON line and closes.
/// A request that reads standard input has more on the connection after its line: the input itself, ending when the
/// command closes its sending side of the connection.
public struct ControlRequest: Codable, Equatable, Sendable {
    public static let currentProtocol = 1
    public static let maximumBytes = 1 << 16
    /// The most standard input one request carries; the app answers `stdinTooLarge` beyond it.
    public static let maximumStandardInputBytes = 1 << 20

    public var `protocol`: Int
    public var argv: [String]
    /// True when the command's standard input follows the request line.
    public var readsStandardInput: Bool
    /// The standard input the app read after the line. It is never encoded: only the connection carries it.
    public var standardInput: Data
    /// Who connected. Filled by the control server from the socket; never encoded on the request line.
    public var caller: ControlCaller?
    /// True when the caller is a named local user granted read-only access. Filled by the control server; never encoded.
    public var readOnly: Bool

    public init(argv: [String], protocol: Int = Self.currentProtocol) {
        self.init(argv: argv, readsStandardInput: false, protocol: `protocol`)
    }

    public init(argv: [String], readsStandardInput: Bool, protocol: Int = Self.currentProtocol) {
        self.protocol = `protocol`
        self.argv = argv
        self.readsStandardInput = readsStandardInput
        standardInput = Data()
        caller = nil
        readOnly = false
    }

    enum CodingKeys: String, CodingKey {
        case `protocol`
        case argv
        case readsStandardInput
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.protocol = try container.decode(Int.self, forKey: .protocol)
        self.argv = try container.decode([String].self, forKey: .argv)
        readsStandardInput = try container.decodeIfPresent(Bool.self, forKey: .readsStandardInput) ?? false
        standardInput = Data()
        caller = nil
        readOnly = false
    }

    /// A request that reads no input is encoded as it always was, so an older app reads it unchanged.
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(`protocol`, forKey: .protocol)
        try container.encode(argv, forKey: .argv)
        if readsStandardInput {
            try container.encode(true, forKey: .readsStandardInput)
        }
    }
}

/// The process at the other end of the control socket.
public struct ControlCaller: Equatable, Sendable {
    public var pid: Int32
    public var uid: UInt32
    public var name: String

    public init(pid: Int32, uid: UInt32, name: String) {
        self.pid = pid
        self.uid = uid
        self.name = name
    }
}

public enum ControlExit: Int32, CaseIterable, Sendable {
    case ok = 0
    case refused = 1
    case usage = 2
    /// A wait ended before the requested state was reached: `--wait`, or `vm wait` / `vm ip --wait`.
    case pending = 3
    case notRunning = 69
    case internalError = 70
    case timedOut = 75
    case forbidden = 77
    /// Only `--host`: ssh could not run the command on that Mac. It is ssh's own exit code.
    case unreachableHost = 255

    public var meaning: String {
        switch self {
        case .ok:
            "success"
        case .refused:
            "the app refused or could not do it"
        case .usage:
            "usage error"
        case .pending:
            "a wait ended before the requested state was reached"
        case .notRunning:
            "the app is not running, or is too old to have a control socket"
        case .internalError:
            "internal error"
        case .timedOut:
            "the app did not answer in time"
        case .forbidden:
            "the socket belongs to another user, the caller has no grant, or a read-only caller asked for a write"
        case .unreachableHost:
            "the Mac named by --host could not be reached over ssh"
        }
    }
}

public struct ControlAppInfo: Codable, Equatable, Sendable {
    public var version: String
    public var build: String
    public var pid: Int32

    public init(version: String, build: String, pid: Int32) {
        self.version = version
        self.build = build
        self.pid = pid
    }
}

/// Which process owns the control socket: the headless daemon, or the menu-bar app.
public enum AnsweringProcess: String, Codable, Equatable, Sendable {
    case daemon
    case menuBar
}

public struct ControlFailure: Codable, Equatable, Sendable {
    public var code: String
    public var message: String
    public var reasons: [String]?
    /// The plan generation in force, on a `--if-generation` conflict.
    public var generation: Int?
    /// The operation a pending command is still carrying out.
    public var id: String?

    public init(code: String, message: String, reasons: [String]? = nil, generation: Int? = nil, id: String? = nil) {
        self.code = code
        self.message = message
        self.reasons = reasons
        self.generation = generation
        self.id = id
    }
}

/// Every reply: `ok`, the exit code the command should end with, the app that answered, and a result or an error.
public struct ControlReply<Result: Encodable>: Encodable {
    public var ok: Bool
    public var exit: Int32
    public var app: ControlAppInfo?
    public var result: Result?
    public var error: ControlFailure?

    public init(app: ControlAppInfo?, result: Result) {
        ok = true
        exit = ControlExit.ok.rawValue
        self.app = app
        self.result = result
    }

    enum CodingKeys: String, CodingKey {
        case ok, exit, app, result, error
    }

    /// `app` is always present, as JSON null when no app answered. Success carries `result` and no `error`;
    /// failure carries `error` and no `result`.
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(ok, forKey: .ok)
        try container.encode(exit, forKey: .exit)
        try container.encode(app, forKey: .app)
        if ok {
            try container.encode(result, forKey: .result)
        } else {
            try container.encode(error, forKey: .error)
        }
    }
}

public extension ControlReply where Result == Empty {
    init(app: ControlAppInfo?, exit: ControlExit, error: ControlFailure) {
        self.init(app: app, exitCode: exit.rawValue, error: error)
    }

    init(app: ControlAppInfo?, exitCode: Int32, error: ControlFailure) {
        ok = false
        exit = exitCode
        self.app = app
        result = nil
        self.error = error
    }
}

public struct Empty: Codable, Equatable, Sendable {
    public init() {}
}

public enum ControlJSON {
    /// One line of JSON with sorted keys, ISO 8601 dates and a trailing newline.
    public static func line(_ value: some Encodable) -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        do {
            return try encoder.encode(value) + Data("\n".utf8)
        } catch {
            return Data(#"{"app":null,"error":{"code":"internal","message":"The reply could not be encoded"},"exit":70,"ok":false}"#.utf8) + Data("\n".utf8)
        }
    }

    public static func failure(
        _ exit: ControlExit, code: String, message: String, reasons: [String]? = nil, generation: Int? = nil,
        id: String? = nil, app: ControlAppInfo? = nil
    ) -> Data {
        line(ControlReply(
            app: app, exit: exit,
            error: ControlFailure(code: code, message: message, reasons: reasons, generation: generation, id: id)
        ))
    }

    /// A failure with an exit code that is not one of the app's own, such as ssh's, when a command speaks for it.
    public static func failure(
        exitCode: Int32, code: String, message: String, reasons: [String]? = nil, generation: Int? = nil, id: String? = nil
    ) -> Data {
        line(ControlReply(
            app: nil, exitCode: exitCode,
            error: ControlFailure(code: code, message: message, reasons: reasons, generation: generation, id: id)
        ))
    }
}

public enum ControlSocket {
    /// Overrides the socket path, for tests and for a separately built copy of the app.
    public static let environmentKey = "TARTELET_CONTROL_SOCKET"
    public static let defaultBundleIdentifier = "dk.shape.Tartelet"
    public static let fileName = "control.sock"
    /// `sun_path` holds 104 bytes including the terminating NUL.
    public static let maximumPathBytes = 103

    /// The socket of the app with this bundle identifier, in the Application Support folder it already owns.
    public static func path(bundleIdentifier: String, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> String {
        home.appending(path: "Library/Application Support/\(bundleIdentifier)/\(fileName)").path(percentEncoded: false)
    }

    /// `TARTELET_CONTROL_SOCKET` when it is set, otherwise the app's default socket.
    public static func resolvedPath(
        bundleIdentifier: String, environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> String {
        environment[environmentKey].flatMap { $0.isEmpty ? nil : $0 } ?? path(bundleIdentifier: bundleIdentifier)
    }
}
