import Foundation

/// `tartelet vm ip` and `tartelet vm wait`: the guest's address, and waiting until it is ready. Neither starts a VM.
public extension ControlCommands {
    /// Seconds `vm wait` stays when `--timeout` is not given, and the most `--wait` or `--timeout` may be.
    static let defaultWaitTimeout = 120
    static let maximumWaitTimeout = 540

    enum GuestErrors {
        public static let notFound = ControlErrorCode(
            "notFound", .usage, "No manual VM has that name, as for `vm start`. A Tart machine a launcher VM runs is that VM's row."
        )
        public static let ambiguous = ControlErrorCode(
            "ambiguous", .usage, "More than one manual VM, or more than one Tart machine behind a launcher VM, has that name."
        )
        public static let notRunning = ControlErrorCode(
            "notRunning", .refused, "The VM is stopped, suspended, starting or shutting down, or its state could not be read. Nothing was started."
        )
        public static let missing = ControlErrorCode("missing", .refused, "Tart no longer lists the machine in its library.")
        public static let libraryUnavailable = ControlErrorCode(
            "libraryUnavailable", .refused, "The machine's Tart library cannot be read."
        )
        public static let noRoute = ControlErrorCode(
            "noRoute", .refused,
            "The VM is a launcher VM that runs no Tart machine Tartelet can reach, so it has no address Tartelet can read."
        )
        public static let noAddress = ControlErrorCode(
            "noAddress", .refused, "The VM is running, but Tart has no IP address for it yet. `--wait S` stays until one appears."
        )
        public static let missingSSHCredentials = ControlErrorCode(
            "missingSSHCredentials", .refused,
            "SSH was asked for, but the guest login Tartelet already has is not set. Nothing about the login is printed."
        )
        public static let timedOut = ControlErrorCode(
            "timedOut", .pending,
            "The wait ended before an address appeared, the VM reported running, or SSH answered. The VM was not started."
        )
        public static let tart = ControlErrorCode("tart", .refused, "Tart itself could not read the guest.")
        public static let cancelled = ControlErrorCode(
            "cancelled", .refused, "The command stopped waiting before this ran, so nothing was changed."
        )

        public static let ip = [
            notFound, ambiguous, notRunning, missing, libraryUnavailable, noRoute, noAddress, timedOut, tart, cancelled
        ]
        public static let wait = [
            notFound, ambiguous, notRunning, missing, libraryUnavailable, noRoute, noAddress, missingSSHCredentials, timedOut, tart,
            cancelled
        ]

        public static func exit(for code: String) -> ControlExit {
            (ip + wait).first { $0.code == code }.flatMap { ControlExit(rawValue: $0.exit) } ?? .refused
        }
    }

    internal static let guest: [ControlCommand] = [
        ControlCommand(
            ["vm", "ip"],
            arguments: ["NAME"],
            flags: [
                ControlFlag(
                    "--wait", value: "S",
                    summary: "Wait up to S seconds for an address to appear: 0 to \(maximumWaitTimeout). Without it, a missing address is refused.",
                    limits: 0 ... maximumWaitTimeout
                )
            ],
            summary: "The running VM's IP address.",
            details: "The VM is found by the name `vm list` shows, including a launcher VM that runs a Tart machine. "
                + "A VM that is not running is refused; this command never starts or resumes one. "
                + "`--wait S` stays until Tart reports an address, and exits 3 when none appears in time.",
            result: "{name, address}",
            errors: GuestErrors.ip
        ),
        ControlCommand(
            ["vm", "wait"],
            arguments: ["NAME"],
            flags: [
                ControlFlag.bool("--ssh", summary: "Also wait until SSH answers in the guest, using the guest login Tartelet already has."),
                ControlFlag(
                    "--timeout", value: "S",
                    summary: "Seconds to wait: 0 to \(maximumWaitTimeout), \(defaultWaitTimeout) when not given.",
                    limits: 0 ... maximumWaitTimeout
                )
            ],
            summary: "Wait until the VM reports running, and with `--ssh` until SSH answers.",
            details: "The VM is found by the name `vm list` shows, including a launcher VM and a slots role. "
                + "This command never starts or resumes a stopped VM. It exits 0 once the VM is running "
                + "(and SSH answers, with `--ssh`), and exits 3 when `--timeout` passes first. Credentials are never printed.",
            result: "{name, state, ssh?}",
            errors: GuestErrors.wait
        )
    ]
}
