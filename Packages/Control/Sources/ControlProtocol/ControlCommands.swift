import Foundation

public struct ControlFlag: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable {
        /// A whole number, zero or more.
        case count
        /// On when given; takes no value.
        case bool
        case string
    }

    public var name: String
    /// What follows the flag, such as `N` or `NAME`; empty for a bool flag.
    public var value: String
    public var summary: String
    public var kind: Kind
    /// May be given more than once; every value is kept, in order. Otherwise the last one counts.
    public var repeatable: Bool
    /// The numbers a count flag takes; any whole number, zero or more, when nil.
    public var limits: ClosedRange<Int>?

    public init(
        _ name: String, value: String, summary: String, kind: Kind = .count, repeatable: Bool = false, limits: ClosedRange<Int>? = nil
    ) {
        self.name = name
        self.value = value
        self.summary = summary
        self.kind = kind
        self.repeatable = repeatable
        self.limits = limits
    }

    public static func bool(_ name: String, summary: String) -> Self {
        Self(name, value: "", summary: summary, kind: .bool)
    }

    var usage: String {
        kind == .bool ? "[\(name)]" : "[\(name) \(value)]" + (repeatable ? "..." : "")
    }
}

/// An error code a command can end with, listed under the command in `schema`.
public struct ControlErrorCode: Codable, Equatable, Sendable {
    public var code: String
    public var exit: Int32
    public var when: String

    public init(_ code: String, _ exit: ControlExit, _ when: String) {
        self.code = code
        self.exit = exit.rawValue
        self.when = when
    }
}

public struct ControlCommand: Codable, Equatable, Sendable {
    public var words: [String]
    /// Names of the values that follow the words, before any flag, such as `NAME`.
    public var arguments: [String]
    /// Names of values that may follow the required ones, such as `KEY` on `settings get`.
    public var optionalArguments: [String]
    /// Names of a group that may repeat after the required and optional values, such as `KEY` `VALUE` on `settings set`.
    public var repeatingArguments: [String]
    /// Names of values taken after the flags, such as `PATH` on `vm copy-file`.
    public var trailingArguments: [String]
    public var flags: [ControlFlag]
    public var summary: String
    public var details: String?
    public var writes: Bool
    /// A write that stops, removes, or runs an arbitrary guest command. Meaningless when `writes` is false.
    public var destructive: Bool
    /// Answered by the command itself, so it works while the app is closed.
    public var answeredLocally: Bool
    /// Listed in `schema` and `help`, but not exposed as an MCP tool.
    public var cliOnly: Bool
    /// A command that does not finish with one JSON envelope. Streaming commands stay CLI-only.
    public var streaming: Bool
    /// The shape of `result` on success, for commands that document one.
    public var result: String?
    /// JSON Schema for `result` on success.
    public var resultSchema: ControlJSONSchema?
    /// The error codes this command can end with, beyond a usage error and the transport's own exits.
    public var errors: [ControlErrorCode]
    /// JSON Schema for `error` on failure.
    public var errorSchema: ControlJSONSchema?
    /// The name of the values taken verbatim after `--`, such as `COMMAND`; nil when the command takes none.
    public var rest: String?

    public var name: String {
        words.joined(separator: " ")
    }

    public var usage: String {
        var words = [name] + arguments.map { "<\($0)>" } + optionalArguments.map { "[<\($0)>]" }
        if !repeatingArguments.isEmpty {
            let group = repeatingArguments.map { "<\($0)>" }.joined(separator: " ")
            words.append(arguments.isEmpty && optionalArguments.isEmpty ? "\(group) [\(group)]..." : "[\(group)]...")
        }
        words += flags.map(\.usage)
        words += trailingArguments.map { "<\($0)>" }
        if let rest {
            words.append("-- <\(rest)>...")
        }
        return words.joined(separator: " ")
    }

    init(
        _ words: [String], arguments: [String] = [], optionalArguments: [String] = [], repeatingArguments: [String] = [],
        flags: [ControlFlag] = [], summary: String,
        details: String? = nil, writes: Bool = false, destructive: Bool = false, answeredLocally: Bool = false,
        cliOnly: Bool = false, streaming: Bool = false, result: String? = nil,
        errors: [ControlErrorCode] = [], rest: String? = nil, trailingArguments: [String] = []
    ) {
        self.words = words
        self.arguments = arguments
        self.optionalArguments = optionalArguments
        self.repeatingArguments = repeatingArguments
        self.trailingArguments = trailingArguments
        self.flags = flags
        self.summary = summary
        self.details = details
        self.writes = writes
        self.destructive = destructive
        self.answeredLocally = answeredLocally
        self.cliOnly = cliOnly || streaming
        self.streaming = streaming
        self.result = result
        resultSchema = nil
        self.errors = errors
        errorSchema = nil
        self.rest = rest
    }
}

public struct ControlUsageError: Error, Equatable {
    public var message: String
}

/// A command as the app reads it: the table's entry, its flags by kind and the values after its words.
public struct ControlInvocation: Equatable, Sendable {
    public var command: ControlCommand
    /// The numbers given to count flags.
    public var counts: [String: Int]
    public var arguments: [String]
    /// The values given to string flags, in order; one value unless the flag is repeatable.
    public var strings: [String: [String]] = [:]
    /// The bool flags given.
    public var switches: Set<String> = []
    /// The values after `--`, verbatim, for a command that takes them.
    public var rest: [String] = []
}

/// The one table behind help, schema, completion and parsing, compiled into both the command and the app.
public enum ControlCommands {
    /// A key marked `?` is left out when it has no value.
    static let vmListResult = "{selectedLibrary, machines:[{name, library?, ownership:external|persistentCopy|launcher, state, stateDetail?, "
        + "inSelectedLibrary, protected, spec?:{cpus,memoryBytes,os}, available:[open|start|shutDown], unavailable:{open?,start?,shutDown?}}], "
        + "otherGuests:[{name?, directory, spec}], hiddenByLauncher:[{name, library, launcher, note}], storeProblem?}"

    public static let all: [ControlCommand] = [
        ControlCommand(
            ["status"],
            summary: "Settings, both pools and their readiness.",
            details: "Readiness is the menu bar's check, which reads the Keychain. Secrets are reported only as set or unset. "
                + "`keepAwakeHold` is true while Tartelet is keeping the Mac from idle sleep. "
                + "`answeringProcess` is `daemon` or `menuBar`, naming the process that owns the control socket. "
                + "`launchAtLogin` is true when the headless daemon starts at login. "
                + "`restoredPools` and `restoredPlan` are true when this run restored runner pools and the slots plan "
                + "after a login-time start. `restoreBlocked` names anything that restore could not carry out."
        ),
        ControlCommand(
            ["capacity"],
            flags: [
                ControlFlag("--macos", value: "N", summary: "Judge N macOS guests instead of the saved count."),
                ControlFlag("--linux", value: "N", summary: "Judge N Linux guests instead of the saved count.")
            ],
            summary: "Whether the host fits the saved pool counts, or the counts given.",
            details: "The same reading as the Settings estimate. It reserves, starts and saves nothing.",
            errors: [ControlErrorCode("unavailable", .refused, "The host capacity reading could not be taken.")]
        ),
        ControlCommand(
            ["images", "list"],
            summary: "Local Tart machines, their size and state, and how a pool or role uses each.",
            details: "Reads the configured Tart home and any library Tartelet already knows. It changes nothing and does not add machines "
                + "to the manual VM list. A Tart machine a launcher VM runs is that launcher's row, not a second one.",
            errors: [
                ControlErrorCode("tartMissing", .refused, "Tart could not be found."),
                ControlErrorCode("libraryUnavailable", .refused, "A Tart library Tartelet reads could not be listed."),
                ControlErrorCode("unavailable", .refused, "A machine's size or state could not be read."),
                ControlErrorCode("storeUnreadable", .internalError, "The slots file that names roles could not be read.")
            ]
        ),
        ControlCommand(
            ["vm", "list"],
            summary: "Manual VMs, what each can do now, and other running guests.",
            details: "Runs discovery as the Settings window does: running guests found in other Tart libraries are added to the saved list of manual VMs. "
                + "A Tart machine a launcher VM runs is that VM's row, not a second one; hiddenByLauncher names a machine left off for that "
                + "reason only when it may be a different machine.",
            result: vmListResult
        ),
        ControlCommand(
            ["vm", "start"],
            arguments: ["NAME"],
            summary: "Start a manual VM after one capacity check.",
            details: "Runs the same check as the Settings window's Start. A VM another tool runs is started "
                + "through the start command saved for it. Refused when the host cannot take it, naming the "
                + "reasons; a refused start changes nothing. Waits until the VM reports running.",
            writes: true,
            errors: [
                ControlErrorCode("notFound", .usage, "No manual VM has that name."),
                ControlErrorCode("ambiguous", .usage, "More than one manual VM has that name."),
                ControlErrorCode("capacity", .refused, "The host cannot take the VM; reasons names why."),
                ControlErrorCode("inProgress", .refused, "The VM is already starting."),
                ControlErrorCode("refused", .refused, "The VM could not be started."),
                ControlErrorCode("cancelled", .refused, "The command stopped waiting before the start ran.")
            ]
        ),
        ControlCommand(
            ["vm", "stop"],
            arguments: ["NAME"],
            summary: "Ask a manual VM to shut down and wait until it has stopped.",
            details: "Runs the same request as the Settings window's Shut Down: the guest's own shutdown, or "
                + "the stop command saved for a VM another tool runs. Never kills the VM. Ends with an error "
                + "naming the VM when it is still running after the wait.",
            writes: true, destructive: true,
            errors: [
                ControlErrorCode("notFound", .usage, "No manual VM has that name."),
                ControlErrorCode("ambiguous", .usage, "More than one manual VM has that name."),
                ControlErrorCode("stillRunning", .refused, "The stop request was delivered but the VM is still running."),
                ControlErrorCode("timedOut", .timedOut, "The stop command did not finish in time."),
                ControlErrorCode("refused", .refused, "The VM refused to shut down."),
                ControlErrorCode("cancelled", .refused, "The command stopped waiting before the stop ran.")
            ]
        ),
        ControlCommand(
            ["history"],
            summary: "The local job history report.",
            details: "Reads what is already recorded. It does not import from GitHub."
        ),
        ControlCommand(["version"], summary: "This command's version and, when it runs, the app's.", answeredLocally: true),
        ControlCommand(["schema"], summary: "Every command, its flags and the exit codes, as JSON.", answeredLocally: true),
        ControlCommand(["help"], summary: "This text; `help <command>` for one command.", answeredLocally: true),
        ControlCommand(
            ["completion"],
            arguments: ["SHELL"],
            summary: "A completion script for zsh, bash or fish, generated from this command table.",
            details: "Prints the script on stdout. Commands, subcommands and flags complete while the app is closed; "
                + "manual VM, role, preset and --host names complete when they can be read. "
                + "CLI-only: success prints the script, not the JSON envelope, so it is not an MCP tool.",
            answeredLocally: true, cliOnly: true
        )
    ] + [
        pool, exec, copyFile, guest, sshConfig, vmManagement, slots, settings, auth, daemon, mcp, events, logs,
        historyImport, allocation, tasks, analytics, autotune, audit, hooks, layout, layoutSize
    ].flatMap { $0 }

    /// The longest command whose words start `argv`, and the arguments after them.
    public static func match(_ argv: [String]) -> (command: ControlCommand, arguments: [String])? {
        all.filter { argv.starts(with: $0.words) }
            .max { $0.words.count < $1.words.count }
            .map { ($0, Array(argv.dropFirst($0.words.count))) }
    }

    public static func parse(_ argv: [String]) throws -> ControlInvocation {
        guard let (command, arguments) = match(argv) else {
            let problem: String
            if argv.isEmpty {
                problem = "No command given"
            } else if argv.first == "auth" {
                // Remaining words may be a secret pasted in the wrong place; never repeat them.
                problem = "Unknown command: auth"
            } else {
                problem = "Unknown command: \(argv.joined(separator: " "))"
            }
            throw ControlUsageError(message: "\(problem). Run `tartelet help` for the list.")
        }
        var remaining = arguments[...]
        let values = try positionalValues(for: command, remaining: &remaining)
        var invocation = ControlInvocation(command: command, counts: [:], arguments: values)
        var trailing: [String] = []
        while let argument = remaining.popFirst() {
            if argument == "--", command.rest != nil {
                invocation.rest = Array(remaining)
                break
            }
            if !command.trailingArguments.isEmpty, !argument.hasPrefix("--") {
                trailing.append(argument)
                continue
            }
            guard let flag = command.flags.first(where: { $0.name == argument }) else {
                if command.words == ["auth", "set"], !argument.hasPrefix("--") {
                    throw ControlUsageError(
                        message: "auth set does not take a secret on the command line. Use --stdin or --env NAME. "
                            + "Usage: tartelet \(command.usage)"
                    )
                }
                throw ControlUsageError(message: "\(command.name) does not take \(argument). Usage: tartelet \(command.usage)")
            }
            switch flag.kind {
            case .bool:
                invocation.switches.insert(flag.name)
            case .count:
                guard let value = remaining.popFirst(), let number = Int(value), number >= 0 else {
                    throw ControlUsageError(message: "\(flag.name) needs a whole number, 0 or more")
                }
                if let limits = flag.limits, !limits.contains(number) {
                    throw ControlUsageError(message: "\(flag.name) needs a whole number from \(limits.lowerBound) to \(limits.upperBound)")
                }
                invocation.counts[flag.name] = number
            case .string:
                guard let value = remaining.popFirst(), !value.isEmpty, !value.hasPrefix("--") else {
                    throw ControlUsageError(message: "\(flag.name) needs a \(flag.value)")
                }
                invocation.strings[flag.name] = (flag.repeatable ? invocation.strings[flag.name] ?? [] : []) + [value]
            }
        }
        if !command.trailingArguments.isEmpty {
            guard trailing.count == command.trailingArguments.count else {
                let missing = command.trailingArguments[min(trailing.count, command.trailingArguments.count - 1)]
                throw ControlUsageError(message: "\(command.name) needs \(missing). Usage: tartelet \(command.usage)")
            }
            invocation.arguments += trailing
        }
        if let rest = command.rest, invocation.rest.isEmpty {
            throw ControlUsageError(message: "\(command.name) needs `--` and a \(rest) after it. Usage: tartelet \(command.usage)")
        }
        try checkLayoutFlags(invocation)
        if command.words == ["vm", "copy-file"] {
            let toGuest = invocation.strings["--to-guest"]?.isEmpty == false
            let fromGuest = invocation.strings["--from-guest"]?.isEmpty == false
            if toGuest == fromGuest {
                throw ControlUsageError(
                    message: "vm copy-file needs exactly one of --to-guest or --from-guest. Usage: tartelet \(command.usage)"
                )
            }
        }
        return invocation
    }

    private static func checkLayoutFlags(_ invocation: ControlInvocation) throws {
        let command = invocation.command
        if command.words == ["layout", "plan"], !invocation.switches.contains("--dry-run") {
            throw ControlUsageError(
                message: "layout plan has no write mode yet; pass --dry-run to see the plan. Usage: tartelet layout plan --dry-run"
            )
        }
        if command.words == ["layout", "size"], let raw = invocation.strings["--dev-share"]?.first {
            guard let share = Double(raw), devShareRange.contains(share) else {
                throw ControlUsageError(
                    message: "--dev-share needs a number from \(devShareRange.lowerBound) to \(devShareRange.upperBound), such as 0.35. "
                        + "Usage: tartelet \(command.usage)"
                )
            }
        }
    }

    private static func positionalValues(
        for command: ControlCommand, remaining: inout ArraySlice<String>
    ) throws -> [String] {
        var values: [String] = []
        while values.count < command.arguments.count, let value = remaining.first, !value.hasPrefix("--") {
            values.append(value)
            remaining = remaining.dropFirst()
        }
        guard values.count == command.arguments.count else {
            let missing = command.arguments[values.count]
            throw ControlUsageError(message: "\(command.name) needs \(missing). Usage: tartelet \(command.usage)")
        }
        while values.count < command.arguments.count + command.optionalArguments.count,
              let value = remaining.first, !value.hasPrefix("--") {
            values.append(value)
            remaining = remaining.dropFirst()
        }
        guard !command.repeatingArguments.isEmpty else {
            return values
        }
        var extra: [String] = []
        while let value = remaining.first, !value.hasPrefix("--") {
            extra.append(value)
            remaining = remaining.dropFirst()
        }
        let width = command.repeatingArguments.count
        guard extra.count >= width, extra.count.isMultiple(of: width) else {
            let names = command.repeatingArguments.joined(separator: " and ")
            throw ControlUsageError(message: "\(command.name) needs \(names) pairs. Usage: tartelet \(command.usage)")
        }
        return values + extra
    }

    /// Topics `help` answers besides a command: `help layout` is the VM layout convention.
    public static let helpTopics = ["layout"]

    public static func helpText(for argv: [String] = []) -> String {
        if argv == ["layout"] {
            return VMLayout.helpText
        }
        if let (command, _) = match(argv), command.name != "help" {
            return (["Usage: tartelet \(command.usage)", "", command.summary] + [command.details].compactMap { $0 }
                + command.flags.map { "  \($0.name)\($0.value.isEmpty ? "" : " " + $0.value)  \($0.summary)" }).joined(separator: "\n") + "\n"
        }
        let width = all.map(\.name.count).max() ?? 0
        let lines = all.map { "  " + $0.name.padding(toLength: width, withPad: " ", startingAt: 0) + "  " + $0.summary }
        let exits = ControlExit.allCases.map { "  \($0.rawValue)  \($0.meaning)" }
        return ([
            "tartelet asks the running Tartelet process, over a private socket. `daemon start` launches the headless daemon; "
                + "every other command never launches the menu-bar app.",
            "Only commands marked as writes in `schema` change anything.",
            "control.readOnlyUsers grants named local users read-only access; their writes exit 77.",
            "",
            "Usage: tartelet <command> [flags]",
            "",
            "Commands:"
        ] + lines + [
            "",
            "Output: one JSON object on stdout with ok, exit, app, and result or error {code, message}.",
            "completion prints a shell script instead of that object.",
            "",
            "Exit codes:"
        ] + exits + [
            "",
            "vm start and vm stop wait for the VM, up to a minute or two.",
            "vm exec waits for its command, up to --timeout S; when the guest command ran, the envelope exit is 0 and result.exitCode is the guest's.",
            "vm copy-file copies a file or folder into or out of a running manual or role VM; an existing destination needs --overwrite.",
            "vm ip returns the running VM's address; --wait S stays until one appears.",
            "vm wait stays until the VM is running, and with --ssh until SSH answers.",
            "ssh-config writes SSH names for manual and role VMs; --print writes nothing, --install adds one Include line.",
            "A slots write returns once the plan is saved; --wait S re-reads `slots` until it settles or S seconds pass.",
            "A slots write with --if-generation N goes ahead only while the plan is still generation N; a mismatch exits 1.",
            "pool start, pool stop and pool drain return once the change is asked for; --wait S stays until the requested state is reached.",
            "auth set reads a secret from --stdin or --env NAME, never from a command-line argument.",
            "daemon start runs Tartelet without the menu-bar UI; daemon stop drains pools and releases the control socket.",
            "events writes NDJSON, one JSON object per line, not the usual envelope; it exits 0 when the stream ends.",
            "A wait that ends pending (exit 3) reports the operation id; `tartelet tasks` lists running operations, and `tasks status ID` returns one.",
            "audit lists control-socket writes oldest first; --last N and --since TIME filter that record.",
            "hooks set saves a host command for a documented event; each run lasts at most \(hookTimeLimitSeconds) seconds.",
            "mcp serve speaks the Model Context Protocol on stdin and stdout; each tool is one control command.",
            "Streaming commands stay CLI-only in `schema` and are not MCP tools.",
            "VMs are named \(VMLayout.pattern) (role dev, ci or agt; os mac or lnx). `tartelet help layout` has the recommended layout, "
                + "`layout check` reads this Mac's, and `layout plan --dry-run` shows the steps. Names are never refused.",
            "",
            "A read can wait on macOS: status reads the Keychain, and capacity, vm list and images list run tart against each Tart library,",
            "which can raise a Files & Folders prompt. While such a prompt waits on a locked screen, the command ends with 75."
        ]).joined(separator: "\n") + "\n"
    }

    public struct Schema: Encodable {
        public var `protocol` = ControlRequest.currentProtocol
        public var envelope = ControlSchemas.envelope
        public var commands = all.map(ControlSchemas.documented)
        public var exits = ControlExit.allCases.map { ControlExitDescription(code: $0.rawValue, meaning: $0.meaning) }
        public var transportErrors = ControlSchemas.transportErrors
        /// JSON Schema of a cache or selective-execution hook report.
        public var hookReport = ControlSchemas.hookReport
        /// The recommended VM layout, as `tartelet help layout` prints it.
        public var layout = VMLayout.convention

        public init() {}
    }
}

public struct ControlExitDescription: Encodable, Equatable, Sendable {
    var code: Int32
    var meaning: String
}
