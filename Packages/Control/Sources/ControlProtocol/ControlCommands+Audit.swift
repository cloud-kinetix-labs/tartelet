import Foundation

/// `tartelet audit`: the record of control-socket writes.
public extension ControlCommands {
    /// How many audit entries the app keeps on disk across restarts.
    static let auditRetention = 1_000

    internal static let audit: [ControlCommand] = [
        ControlCommand(
            ["audit"],
            flags: [
                ControlFlag("--last", value: "N", summary: "Return only the most recent N entries, still oldest first."),
                ControlFlag(
                    "--since", value: "TIME",
                    summary: "Return entries at or after TIME, an ISO 8601 timestamp.",
                    kind: .string
                )
            ],
            summary: "Control-socket writes, oldest first, as JSON.",
            details: "Each entry records one write the app received: a timestamp, the command, its non-secret arguments, "
                + "the caller, the outcome, and the error code when the write was refused. `slots` writes also record the "
                + "plan generation before and after. Read-only commands are not recorded, and neither is a request the socket refuses "
                + "before it reaches a command, such as standard input over the size limit or one that never ended. "
                + "`--last N` keeps the most recent N entries; `--since TIME` keeps entries at or after that ISO 8601 timestamp. Both may be given: `--since` "
                + "filters first, then `--last` keeps the newest of those. Entries are always oldest first. A negative or "
                + "non-numeric N, or a TIME that is not ISO 8601, exits 2. Secret values never appear. For `vm exec` an entry "
                + "keeps the VM, the flags and the program name, for `hooks set` the event, and for `vm launcher` the "
                + "flags without their start, stop and status commands; the rest of a command line shows as `[not recorded]`. "
                + "The auto-tuning controller records each decision as command `analytics autotune`, caller `autotune`, "
                + "outcome changed, skipped, kept, rolledBack or cancelled, with reason, detail and evidence; its arguments are "
                + "each target's key, old and new value. "
                + "The app keeps the most recent \(auditRetention) entries across restarts.",
            result: "{entries:[{timestamp, command, arguments, caller:{pid, uid, name}, outcome, errorCode?, "
                + "generationBefore?, generationAfter?, reason?, detail?, evidence?:[{metric, value}]}], retention}",
            errors: []
        )
    ]
}
