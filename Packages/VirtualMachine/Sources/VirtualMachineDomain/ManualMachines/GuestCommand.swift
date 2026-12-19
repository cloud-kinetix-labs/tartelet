import Foundation

/// A command run inside a guest by its Tart guest agent: the program and its arguments as given, with no shell to read
/// them unless the command is one.
public struct GuestCommand: Equatable, Sendable {
    /// The most that is kept of each of the command's outputs; the rest is read and dropped.
    public static let outputLimit = 1 << 20

    public var arguments: [String]
    /// A user of the guest to run as; nil for the user its Tart agent runs as.
    public var user: String?
    /// How long the command may run before Tartelet stops waiting for it.
    public var timeout: Duration
    /// What the command reads on its standard input, until there is no more.
    public var standardInput: Data

    public init(arguments: [String], user: String? = nil, timeout: Duration, standardInput: Data = Data()) {
        self.arguments = arguments
        self.user = user
        self.timeout = timeout
        self.standardInput = standardInput
    }
}

public struct GuestCommandResult: Equatable, Sendable {
    public var exitCode: Int32
    public var stdout: String
    public var stderr: String
    public var stdoutTruncated: Bool
    public var stderrTruncated: Bool

    public init(exitCode: Int32, stdout: String = "", stderr: String = "", stdoutTruncated: Bool = false, stderrTruncated: Bool = false) {
        self.exitCode = exitCode
        self.stdout = stdout
        self.stderr = stderr
        self.stdoutTruncated = stdoutTruncated
        self.stderrTruncated = stderrTruncated
    }
}

/// Why a command did not run in a guest. `guestAgent` and `timedOut` are the only ones under which it may have started.
public struct GuestCommandError: LocalizedError, Equatable {
    public enum Code: String, CaseIterable, Sendable {
        case notFound
        case ambiguous
        case notRunning
        case missing
        case libraryUnavailable
        /// A launcher VM that runs no Tart machine Tartelet can reach, such as one another tool virtualizes.
        case noRoute
        /// The guest's Tart agent did not answer, or could not start the command.
        case guestAgent
        case timedOut
        case tart
        /// An ephemeral runner clone that belongs to a runner pool.
        case poolGuest
    }

    public var code: Code
    public var message: String

    public init(_ code: Code, _ message: String) {
        self.code = code
        self.message = message
    }

    public var errorDescription: String? {
        message
    }
}
