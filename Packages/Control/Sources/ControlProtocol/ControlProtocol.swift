import Foundation

/// One JSON line from the command to the app. The app answers with one JSON line and closes.
public struct ControlRequest: Codable, Equatable, Sendable {
    public static let currentProtocol = 1
    public static let maximumBytes = 1 << 16

    public var `protocol`: Int
    public var argv: [String]

    public init(argv: [String], protocol: Int = Self.currentProtocol) {
        self.protocol = `protocol`
        self.argv = argv
    }
}

public enum ControlExit: Int32, CaseIterable, Sendable {
    case ok = 0
    case refused = 1
    case usage = 2
    /// Only `--wait`: the change was saved and is still being carried out when the wait ended.
    case pending = 3
    case notRunning = 69
    case internalError = 70
    case timedOut = 75
    case forbidden = 77

    public var meaning: String {
        switch self {
        case .ok:
            "success"
        case .refused:
            "the app refused or could not do it"
        case .usage:
            "usage error"
        case .pending:
            "--wait ended while the saved change was still being carried out"
        case .notRunning:
            "the app is not running, or is too old to have a control socket"
        case .internalError:
            "internal error"
        case .timedOut:
            "the app did not answer in time"
        case .forbidden:
            "the socket belongs to another user"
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

public struct ControlFailure: Codable, Equatable, Sendable {
    public var code: String
    public var message: String
    public var reasons: [String]?

    public init(code: String, message: String, reasons: [String]? = nil) {
        self.code = code
        self.message = message
        self.reasons = reasons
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
}

public extension ControlReply where Result == Empty {
    init(app: ControlAppInfo?, exit: ControlExit, error: ControlFailure) {
        ok = false
        self.exit = exit.rawValue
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
            return Data(#"{"error":{"code":"internal","message":"The reply could not be encoded"},"exit":70,"ok":false}"#.utf8) + Data("\n".utf8)
        }
    }

    public static func failure(
        _ exit: ControlExit, code: String, message: String, reasons: [String]? = nil, app: ControlAppInfo? = nil
    ) -> Data {
        line(ControlReply(app: app, exit: exit, error: ControlFailure(code: code, message: message, reasons: reasons)))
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
}
