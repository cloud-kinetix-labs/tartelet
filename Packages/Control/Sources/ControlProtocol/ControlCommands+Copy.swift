import Foundation

/// `tartelet vm copy-file`: a file or folder copied into or out of a running manual VM or slots role VM.
public extension ControlCommands {
    enum CopyErrors {
        public static let notFound = ControlErrorCode(
            "notFound", .usage, "No manual VM has that name, as for `vm start`. A Tart machine a launcher VM runs is that VM's row."
        )
        public static let ambiguous = ControlErrorCode(
            "ambiguous", .usage, "More than one manual VM, or more than one Tart machine behind a launcher VM, has that name. Nothing was copied."
        )
        public static let notRunning = ControlErrorCode(
            "notRunning", .refused, "The VM is stopped, suspended, starting or shutting down, or its state could not be read. Nothing was copied."
        )
        public static let missing = ControlErrorCode("missing", .refused, "Tart no longer lists the machine in its library. Nothing was copied.")
        public static let libraryUnavailable = ControlErrorCode(
            "libraryUnavailable", .refused, "The machine's Tart library cannot be read. Nothing was copied."
        )
        public static let noRoute = ControlErrorCode(
            "noRoute", .refused,
            "The VM is a launcher VM that runs no Tart machine Tartelet can reach, such as one another tool virtualizes. "
                + "Tartelet has no way to copy files into or out of it."
        )
        public static let poolGuest = ControlErrorCode(
            "poolGuest", .refused,
            "The name is an ephemeral runner guest that belongs to a runner pool. vm copy-file works only on manual VMs and slots role VMs. Nothing was copied."
        )
        public static let missingSource = ControlErrorCode(
            "missingSource", .refused, "The source path does not exist. Nothing was copied."
        )
        public static let destinationExists = ControlErrorCode(
            "destinationExists", .refused, "The destination already exists. Pass --overwrite to replace it. Nothing was changed."
        )
        public static let guestAgent = ControlErrorCode(
            "guestAgent", .refused, "The VM runs, but its Tart guest agent did not answer or could not copy the file."
        )
        public static let tart = ControlErrorCode("tart", .refused, "Tart itself could not copy the file, such as when it cannot be found.")
        public static let copyFailed = ControlErrorCode(
            "copyFailed", .refused, "The copy did not finish. The destination was left unchanged when that could be told."
        )
        public static let cancelled = ControlErrorCode(
            "cancelled", .refused, "The command stopped waiting before this ran, so nothing was changed."
        )

        public static let all = [
            notFound, ambiguous, notRunning, missing, libraryUnavailable, noRoute, poolGuest, missingSource, destinationExists,
            guestAgent, tart, copyFailed, cancelled
        ]

        public static func exit(for code: String) -> ControlExit {
            all.first { $0.code == code }.flatMap { ControlExit(rawValue: $0.exit) } ?? .refused
        }
    }

    internal static let copyFileResult = "{vm, destination, bytesCopied}"

    internal static let copyFile: [ControlCommand] = [
        ControlCommand(
            ["vm", "copy-file"],
            arguments: ["NAME"],
            flags: [
                ControlFlag(
                    "--to-guest", value: "HOST",
                    summary: "Copy the host file or folder HOST into the guest. Give the guest destination after the flags.",
                    kind: .string
                ),
                ControlFlag(
                    "--from-guest", value: "GUEST",
                    summary: "Copy the guest file or folder GUEST out to the host. Give the host destination after the flags.",
                    kind: .string
                ),
                ControlFlag.bool("--overwrite", summary: "Replace an existing destination. Without it, an existing destination is refused and left unchanged.")
            ],
            summary: "Copy a file or folder into or out of a running manual VM or slots role VM.",
            details: "Give exactly one of `--to-guest HOST` and `--from-guest GUEST`, then the other path. "
                + "A VM is found by the name `vm list` shows, including a launcher VM or slots role that runs a Tart machine. "
                + "A stopped VM is refused and never started. An ephemeral runner guest that belongs to a runner pool is refused. "
                + "An existing destination is refused unless `--overwrite` is given, and nothing changes. "
                + "The reply names the destination and the bytes copied.",
            writes: true, destructive: true, result: copyFileResult, errors: CopyErrors.all, trailingArguments: ["PATH"]
        )
    ]
}
