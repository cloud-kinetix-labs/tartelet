import Foundation

/// Observability and ops: event stream, log export, history import, and allocation review.
public extension ControlCommands {
    enum OpsErrors {
        public static let unauthorized = ControlErrorCode(
            "unauthorized", .refused, "GitHub refused the history read: the App is missing or not allowed to read Actions."
        )
        public static let unreachable = ControlErrorCode(
            "unreachable", .refused, "GitHub could not be reached, so job history was not imported."
        )
        public static let unwritable = ControlErrorCode(
            "unwritable", .refused, "The output path could not be written. No partial file or archive was left behind."
        )
        public static let unavailable = ControlErrorCode(
            "unavailable", .refused, "The host capacity reading could not be taken."
        )
    }

    /// How many events the app keeps on disk across restarts.
    static let eventRetention = 1_000

    internal static let events: [ControlCommand] = [
        ControlCommand(
            ["events"],
            flags: [
                ControlFlag("--type", value: "TYPE", summary: "Only events of this type. May be given more than once.", kind: .string, repeatable: true),
                ControlFlag("--since", value: "SEQ", summary: "Replay retained events with seq greater than SEQ, then stream."),
                ControlFlag("--last", value: "N", summary: "Replay the most recent N retained events, then stream."),
                ControlFlag("--count", value: "N", summary: "Stop after N event lines."),
                ControlFlag("--duration", value: "S", summary: "Stop after S seconds.")
            ],
            summary: "Stream lifecycle and state changes as NDJSON, one JSON object per line.",
            details: "Each event line carries a monotonically increasing `seq` that is never reused across app restarts, a `type`, "
                + "a `timestamp`, and `data`. Types include poolStarted, poolStopped, poolDraining, runnerStarting, runnerStopping, "
                + "vmStarting, vmStopping, slotsGenerationSaved, slotsGenerationSettled, slotsGenerationBlocked, "
                + "slotsRoleRestart, runnerFinished, hookRan, settingsChanged and audit. "
                + "An `audit` event is one control-socket write: `data` carries command, arguments, caller, outcome, "
                + "errorCode when refused, and plan generation before and after a slots write. "
                + "`--since SEQ` first replays retained events with seq greater than SEQ, then streams new events without gaps or duplicates. "
                + "When SEQ is older than the retained history, the stream begins with an `eventsTruncated` line naming the oldest retained seq. "
                + "`--last N` replays the most recent N retained events, then streams; a negative or non-numeric N exits 2. "
                + "The app keeps the most recent \(eventRetention) events across restarts. Secrets are redacted. "
                + "Stdout is NDJSON, not the usual envelope. The command exits 0 when the stream ends or the client disconnects cleanly. "
                + "A failure before the stream starts is the usual JSON envelope. "
                + "Streaming, so it stays CLI-only and is not an MCP tool.",
            streaming: true,
            result: "{seq, type, timestamp, data} or {type:eventsTruncated, oldestSeq, timestamp}",
            errors: []
        )
    ]

    internal static let logs: [ControlCommand] = [
        ControlCommand(
            ["logs", "export"],
            flags: [
                ControlFlag("--output", value: "PATH", summary: "Write to PATH instead of the default destination.", kind: .string),
                ControlFlag.bool("--bundle", summary: "Write one zip archive of redacted logs, snapshots, history, events and a manifest.")
            ],
            summary: "Export redacted logs, or a diagnostic bundle, without sending anything anywhere.",
            details: "Without `--bundle`, logs go to `--output PATH` or, when that flag is omitted, into the reply as standard output. "
                + "The reply reports where they went. `--bundle` writes one zip containing redacted logs, snapshots of status, slots, "
                + "capacity and vm list, the local history report, recent events, and a manifest listing each entry. "
                + "The reply reports the archive path. Secrets are redacted in every entry. An unwritable path exits 1 and leaves no partial archive.",
            result: "{destination, path?, bytes} or {path, entries}",
            errors: [OpsErrors.unwritable]
        )
    ]

    internal static let historyImport: [ControlCommand] = [
        ControlCommand(
            ["history", "import"],
            flags: [
                ControlFlag(
                    "--wait", value: "S",
                    summary: "Stay until the import finishes, for up to S seconds. Ends 3 with the operation id when it is still running."
                )
            ],
            summary: "Import job history from GitHub.",
            details: "Reads eligible jobs from GitHub and stores them in the local 28-day history, including each job's name and "
                + "step timings. When a job uploaded a JUnit XML artifact, import also stores test counts, failing names and the "
                + "slowest tests. Jobs without one are marked as having no test data. Running it again updates the same attempts "
                + "in place and does not duplicate jobs or steps. Import stays read-only on GitHub and never stores secrets or raw "
                + "log bodies. `tartelet history` still reads only what is already stored. "
                + "Without `--wait`, the command stays until the import finishes. `--wait S` ends 3 with the operation id when S seconds "
                + "pass first; the app goes on with the import.",
            writes: true,
            result: "{added, updated, jobs, state, id?}",
            errors: [
                OpsErrors.unauthorized, OpsErrors.unreachable,
                ControlErrorCode(
                    "stillPending", .pending,
                    "--wait ended while the history import was still running. The error carries the operation id."
                )
            ]
        )
    ]

    internal static let allocation: [ControlCommand] = [
        ControlCommand(
            ["allocation", "check"],
            summary: "The job-allocation review as JSON, without changing anything.",
            details: "Replays local history the way Settings Check allocation does. It saves nothing and starts or stops nothing.",
            result: "{current, suggestion?, reasons, comparisons, assumedAlwaysAvailable}",
            errors: [OpsErrors.unavailable]
        ),
        ControlCommand(
            ["allocation", "apply"],
            flags: [
                ControlFlag.bool("--dry-run", summary: "Report the same count changes and save nothing.")
            ],
            summary: "Apply the reviewed allocation, or preview it with --dry-run.",
            details: "Runs the same review as `allocation check`. When a suggestion can be saved, writes both pool counts. "
                + "`--dry-run` reports those changes and applies nothing. Saving starts or stops nothing.",
            writes: true,
            result: "{dryRun, changed, current, proposed?, saved, reasons}",
            errors: [OpsErrors.unavailable]
        )
    ]
}
