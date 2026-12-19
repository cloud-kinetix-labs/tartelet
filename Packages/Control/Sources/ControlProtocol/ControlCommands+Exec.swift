import Foundation

/// `tartelet vm exec`: a command run inside a manual VM or slots role VM through Tart's guest agent, asked of the app as every write is.
public extension ControlCommands {
    /// Seconds a command may run when `--timeout` is not given, and the most it may be given. The app gives up on any
    /// request after ten minutes, so the most leaves time for the command's input.
    public static let defaultExecTimeout = 120
    public static let maximumExecTimeout = 540

    /// Every error code `vm exec` can end with beyond `usage` and the transport's own exits. The app's codes and these
    /// are checked against each other in tests.
    enum ExecErrors {
        public static let notFound = ControlErrorCode(
            "notFound", .usage, "No manual VM has that name, as for `vm start`. A Tart machine a launcher VM runs is that VM's row."
        )
        public static let ambiguous = ControlErrorCode(
            "ambiguous", .usage, "More than one manual VM, or more than one Tart machine behind a launcher VM, has that name. No command was run."
        )
        public static let notRunning = ControlErrorCode(
            "notRunning", .refused, "The VM is stopped, suspended, starting or shutting down, or its state could not be read. No command was run."
        )
        public static let missing = ControlErrorCode("missing", .refused, "Tart no longer lists the machine in its library. No command was run.")
        public static let libraryUnavailable = ControlErrorCode(
            "libraryUnavailable", .refused, "The machine's Tart library cannot be read. No command was run."
        )
        public static let noRoute = ControlErrorCode(
            "noRoute", .refused,
            "The VM is a launcher VM that runs no Tart machine Tartelet can reach, such as one another tool virtualizes. "
                + "Tartelet has no way to run a command inside it."
        )
        public static let guestAgent = ControlErrorCode(
            "guestAgent", .refused,
            "The VM runs, but its Tart guest agent did not answer or could not start the command, which did not run. "
                + "A program that is not on the guest agent's PATH is the usual cause: give its full path."
        )
        public static let timedOut = ControlErrorCode(
            "timedOut", .timedOut,
            "The command outlasted --timeout. Tartelet stopped waiting; the command may still be running in the VM. "
                + "Not the app failing to answer, which is also 75 and is said so in the message."
        )
        public static let tart = ControlErrorCode("tart", .refused, "Tart itself could not run the command, such as when it cannot be found.")
        public static let poolGuest = ControlErrorCode(
            "poolGuest", .refused,
            "The name is an ephemeral runner guest that belongs to a runner pool. vm exec runs only in manual VMs and slots role VMs. No command was run."
        )
        /// Raised by the app before any VM is asked, so without the app in the reply.
        public static let stdinTooLarge = ControlErrorCode(
            "stdinTooLarge", .refused, "The command's standard input is larger than 1 MiB, so it was not passed on."
        )
        public static let stdinTimeout = ControlErrorCode(
            "stdinTimeout", .timedOut,
            "Standard input sent to the app did not end within a minute, so the request was not run. The command reads its "
                + "whole standard input before it asks the app, so this is a slow connection's doing, never a slow input's."
        )
        /// `--host` only, decided by the command itself, so without the app in the reply.
        public static let unknownHost = ControlErrorCode(
            "unknownHost", .usage, "--host names a Mac that the hosts file does not list."
        )
        public static let hostsFile = ControlErrorCode(
            "hostsFile", .usage, "The hosts file that --host reads could not be read."
        )
        public static let unreachableHost = ControlErrorCode(
            "unreachableHost", .unreachableHost, "--host: ssh could not run the command on that Mac. The message is ssh's own."
        )

        public static let all = [
            notFound, ambiguous, notRunning, missing, libraryUnavailable, noRoute, guestAgent, timedOut, tart, poolGuest, stdinTooLarge,
            stdinTimeout, unknownHost, hostsFile, unreachableHost
        ]

        public static func exit(for code: String) -> ControlExit {
            all.first { $0.code == code }.flatMap { ControlExit(rawValue: $0.exit) } ?? .refused
        }
    }

    /// A key marked `?` is left out when it has no value.
    internal static let execResult = "{vm, exitCode, stdout, stderr, stdoutTruncated, stderrTruncated}"

    internal static let exec: [ControlCommand] = [
        ControlCommand(
            ["vm", "exec"],
            arguments: ["NAME"],
            flags: [
                ControlFlag(
                    "--timeout", value: "S",
                    summary: "Seconds the command may run: 1 to \(maximumExecTimeout), \(defaultExecTimeout) when not given.",
                    limits: 1 ... maximumExecTimeout
                ),
                ControlFlag("--user", value: "USER", summary: "Run as this user in the VM, through sudo without a password prompt.", kind: .string),
                ControlFlag("--host", value: "NAME", summary: "Ask the Mac named NAME in the hosts file, over ssh, instead of this one.", kind: .string)
            ],
            summary: "Run a command inside a running manual VM or slots role VM and wait for its answer.",
            details: "The command runs in no shell, exactly as given after `--`; give `-- sh -c '…'` for one. A VM is found by name "
                + "in any Tart library, and so is the Tart machine a launcher VM or slots role runs. A stopped VM is refused and never started. "
                + "An ephemeral runner guest that belongs to a runner pool is refused, and nothing runs. "
                + "Its standard input, when a pipe or a file, is passed through, up to 1 MiB; anything else, such as a terminal, is left alone. "
                + "When the guest command ran, the envelope exit is 0 and result.exitCode holds the guest's own exit code. "
                + "The reply holds the first 1 MiB of each of its outputs. A program is found on the guest agent's PATH, not a login shell's: give full paths. "
                + "Guest login credentials never appear in the reply.",
            writes: true, destructive: true, result: execResult, errors: ExecErrors.all, rest: "COMMAND"
        )
    ]
}
