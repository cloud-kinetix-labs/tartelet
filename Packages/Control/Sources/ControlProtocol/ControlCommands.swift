import Foundation

public struct ControlFlag: Codable, Equatable, Sendable {
    /// Every flag takes a whole number of guests, zero or more.
    public var name: String
    public var value: String
    public var summary: String

    public init(_ name: String, value: String, summary: String) {
        self.name = name
        self.value = value
        self.summary = summary
    }
}

public struct ControlCommand: Codable, Equatable, Sendable {
    public var words: [String]
    /// Names of the values that follow the words, before any flag, such as `NAME`.
    public var arguments: [String]
    public var flags: [ControlFlag]
    public var summary: String
    public var details: String?
    public var writes: Bool
    /// Answered by the command itself, so it works while the app is closed.
    public var answeredLocally: Bool

    public var name: String {
        words.joined(separator: " ")
    }

    public var usage: String {
        ([name] + arguments.map { "<\($0)>" } + flags.map { "[\($0.name) \($0.value)]" }).joined(separator: " ")
    }

    init(
        _ words: [String], arguments: [String] = [], flags: [ControlFlag] = [], summary: String,
        details: String? = nil, writes: Bool = false, answeredLocally: Bool = false
    ) {
        self.words = words
        self.arguments = arguments
        self.flags = flags
        self.summary = summary
        self.details = details
        self.writes = writes
        self.answeredLocally = answeredLocally
    }
}

public struct ControlUsageError: Error, Equatable {
    public var message: String
}

/// A command as the app reads it: the table's entry, the numbers given to its flags and the values after its words.
public struct ControlInvocation: Equatable, Sendable {
    public var command: ControlCommand
    public var counts: [String: Int]
    public var arguments: [String]
}

/// The one table behind help, schema and parsing, compiled into both the command and the app.
public enum ControlCommands {
    public static let all: [ControlCommand] = [
        ControlCommand(
            ["status"],
            summary: "Settings, both pools and their readiness.",
            details: "Readiness is the menu bar's check, which reads the Keychain. Secrets are reported only as set or unset."
        ),
        ControlCommand(
            ["capacity"],
            flags: [
                ControlFlag("--macos", value: "N", summary: "Judge N macOS guests instead of the saved count."),
                ControlFlag("--linux", value: "N", summary: "Judge N Linux guests instead of the saved count.")
            ],
            summary: "Whether the host fits the saved pool counts, or the counts given.",
            details: "The same reading as the Settings estimate. It reserves, starts and saves nothing."
        ),
        ControlCommand(
            ["vm", "list"],
            summary: "Manual VMs, what each can do now, and other running guests.",
            details: "Runs discovery as the Settings window does: running guests found in other Tart libraries are added to the saved list of manual VMs."
        ),
        ControlCommand(
            ["vm", "start"],
            arguments: ["NAME"],
            summary: "Start a manual VM after one capacity check.",
            details: "Runs the same check as the Settings window's Start. A VM another tool runs is started "
                + "through the start command saved for it. Refused when the host cannot take it, naming the "
                + "reasons; a refused start changes nothing. Waits until the VM reports running.",
            writes: true
        ),
        ControlCommand(
            ["vm", "stop"],
            arguments: ["NAME"],
            summary: "Ask a manual VM to shut down and wait until it has stopped.",
            details: "Runs the same request as the Settings window's Shut Down: the guest's own shutdown, or "
                + "the stop command saved for a VM another tool runs. Never kills the VM. Ends with an error "
                + "naming the VM when it is still running after the wait.",
            writes: true
        ),
        ControlCommand(
            ["history"],
            summary: "The local job history report.",
            details: "Reads what is already recorded. It does not import from GitHub."
        ),
        ControlCommand(["version"], summary: "This command's version and, when it runs, the app's.", answeredLocally: true),
        ControlCommand(["schema"], summary: "Every command, its flags and the exit codes, as JSON.", answeredLocally: true),
        ControlCommand(["help"], summary: "This text; `help <command>` for one command.", answeredLocally: true)
    ]

    /// The longest command whose words start `argv`, and the arguments after them.
    public static func match(_ argv: [String]) -> (command: ControlCommand, arguments: [String])? {
        all.filter { argv.starts(with: $0.words) }
            .max { $0.words.count < $1.words.count }
            .map { ($0, Array(argv.dropFirst($0.words.count))) }
    }

    public static func parse(_ argv: [String]) throws -> ControlInvocation {
        guard let (command, arguments) = match(argv) else {
            let problem = argv.isEmpty ? "No command given" : "Unknown command: \(argv.joined(separator: " "))"
            throw ControlUsageError(message: "\(problem). Run `tartelet help` for the list.")
        }
        var counts: [String: Int] = [:]
        var values: [String] = []
        var remaining = arguments[...]
        while values.count < command.arguments.count, let value = remaining.first, !value.hasPrefix("--") {
            values.append(value)
            remaining = remaining.dropFirst()
        }
        guard values.count == command.arguments.count else {
            let missing = command.arguments[values.count]
            throw ControlUsageError(message: "\(command.name) needs \(missing). Usage: tartelet \(command.usage)")
        }
        while let argument = remaining.popFirst() {
            guard let flag = command.flags.first(where: { $0.name == argument }) else {
                throw ControlUsageError(message: "\(command.name) does not take \(argument). Usage: tartelet \(command.usage)")
            }
            guard let value = remaining.popFirst(), let number = Int(value), number >= 0 else {
                throw ControlUsageError(message: "\(flag.name) needs a whole number, 0 or more")
            }
            counts[flag.name] = number
        }
        return ControlInvocation(command: command, counts: counts, arguments: values)
    }

    public static func helpText(for argv: [String] = []) -> String {
        if let (command, _) = match(argv), command.name != "help" {
            return (["Usage: tartelet \(command.usage)", "", command.summary] + [command.details].compactMap { $0 }
                + command.flags.map { "  \($0.name) \($0.value)  \($0.summary)" }).joined(separator: "\n") + "\n"
        }
        let width = all.map(\.name.count).max() ?? 0
        let lines = all.map { "  " + $0.name.padding(toLength: width, withPad: " ", startingAt: 0) + "  " + $0.summary }
        let exits = ControlExit.allCases.map { "  \($0.rawValue)  \($0.meaning)" }
        return ([
            "tartelet asks the running Tartelet app, over a private socket, and never launches it.",
            "Only commands marked as writes in `schema` change anything.",
            "",
            "Usage: tartelet <command> [flags]",
            "",
            "Commands:"
        ] + lines + [
            "",
            "Output: one JSON object on stdout with ok, exit, app, and result or error {code, message}.",
            "",
            "Exit codes:"
        ] + exits + [
            "",
            "vm start and vm stop wait for the VM, up to a minute or two.",
            "",
            "A read can wait on macOS: status reads the Keychain, and capacity and vm list run tart against each Tart library,",
            "which can raise a Files & Folders prompt. While such a prompt waits on a locked screen, the command ends with 75."
        ]).joined(separator: "\n") + "\n"
    }

    public struct Schema: Encodable {
        public var `protocol` = ControlRequest.currentProtocol
        public var commands = all
        public var exits = ControlExit.allCases.map { ControlExitDescription(code: $0.rawValue, meaning: $0.meaning) }

        public init() {}
    }
}

public struct ControlExitDescription: Encodable {
    var code: Int32
    var meaning: String
}
