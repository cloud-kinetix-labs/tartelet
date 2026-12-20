import Foundation

/// `analytics autotune`: an opt-in controller that applies `analytics diagnose`'s pool-count and VM size advice within limits.
public extension ControlCommands {
    enum AutotuneErrors {
        public static let disabled = ControlErrorCode(
            "disabled", .refused, "Auto-tuning is off, so `run` changes nothing. `--dry-run` still shows what it would do."
        )
        public static let busy = ControlErrorCode(
            "busy", .refused, "Another auto-tuning run is still deciding; nothing was changed by this one."
        )
        public static let stateUnreadable = ControlErrorCode(
            "stateUnreadable", .refused,
            "The controller's state file could not be read, so it cannot tell whether a change is in its holdout. Nothing was changed."
        )
    }

    /// How often the app runs the controller while it is enabled.
    static let autotuneTickSeconds = 900
    /// Fewest finished jobs of the changed pool, before and during the holdout, that judge a change.
    static let autotuneMinimumJobs = 5
    /// Queue waits below this many seconds at p90 count as this many when comparing, so a quiet queue never reads as a regression.
    static let autotuneQueueFloorSeconds = 30
    /// Failure rates below this count as this when comparing.
    static let autotuneFailureFloor = 0.05
    static let autotuneMaximumVCPUs = 128
    static let autotuneMaximumMemoryGiB = 1_024

    internal static let autotuneResult = "{dryRun, enabled, decisions:[{at, action, reason, detail, type?, confidence?, "
        + "targets:[{key, from, to}], evidence:[{metric, value}]}]}"

    internal static let autotune: [ControlCommand] = [
        ControlCommand(
            ["analytics", "autotune", "status"],
            summary: "Whether auto-tuning is on, its guardrails, the change in holdout, the last decision and the next eligible time.",
            details: "Reads the `autotune.*` settings and the controller's state. `pending` is the change whose holdout is running, "
                + "with its previous values. `nextEligibleAt` is when the controller may next make a change: the end of the holdout "
                + "while one runs, the earliest cooldown end when every target with limits is cooling down, or null when it may act "
                + "now. `cooldowns` lists each target still cooling down. `blocked` lists values a rollback rejected; they are "
                + "not applied again until `analytics autotune enable` runs. Changes nothing.",
            result: "{enabled, guardrails:{macOSCount?:{min,max}, linuxCount?, vcpus?, memoryGiB?, templates, cooldownSeconds, "
                + "holdoutSeconds, regressionPercent, minimumConfidence}, tickSeconds, pending?:{targets:[{key, from, to}], "
                + "appliedAt, holdoutEndsAt}, lastDecision?, nextEligibleAt?, cooldowns:[{key, until}], blocked:[{key, value}], "
                + "storageProblem?}",
            errors: []
        ),
        ControlCommand(
            ["analytics", "autotune", "enable"],
            summary: "Turn auto-tuning on and forget values a rollback rejected.",
            details: "Sets `autotune.enabled` true through `settings set`. Nothing changes until a run finds advice inside the "
                + "guardrails: a pool count or VM size without `autotune.*` limits is never changed.",
            writes: true,
            result: "{enabled, changed}",
            errors: [AutotuneErrors.busy, AutotuneErrors.stateUnreadable]
        ),
        ControlCommand(
            ["analytics", "autotune", "disable"],
            summary: "Turn auto-tuning off. Current values stay as they are and a pending holdout is cancelled.",
            details: "Sets `autotune.enabled` false through `settings set`. No further change or rollback is made; a change in "
                + "its holdout keeps its new values and is no longer judged. Turning it off with `settings set` has the same "
                + "effect at the next run.",
            writes: true,
            result: "{enabled, changed, cancelledHoldout}",
            errors: [AutotuneErrors.stateUnreadable]
        ),
        ControlCommand(
            ["analytics", "autotune", "run"],
            flags: [
                ControlFlag.bool("--dry-run", summary: "Report the decisions and the change it would make, and apply nothing.")
            ],
            summary: "One controller pass now: judge a finished holdout, or apply one recommendation inside the guardrails.",
            details: "The app also runs this every \(autotuneTickSeconds) seconds while auto-tuning is on. A run first judges a "
                + "change whose holdout ended: it runs `history import`, then compares this Mac's queue wait (p90) and failure rate for the changed pool over "
                + "the holdout against the same length of time before the change, and rolls back to the previous values when either "
                + "is worse by more than `autotune.regressionPercent` (queue waits under \(autotuneQueueFloorSeconds) s and "
                + "failure rates under \(Int(autotuneFailureFloor * 100))% count as those floors). Fewer than "
                + "\(autotuneMinimumJobs) finished jobs on either side keeps the change, as insufficientEvidence. A value someone "
                + "changed since is never rolled back. While a holdout runs nothing else changes. Otherwise it reads "
                + "`analytics diagnose` for this Mac and takes the highest-ranked vmRightSize or poolRebalance recommendation that "
                + "passes every guardrail: confidence at least `autotune.minimumConfidence`, the target's `autotune.*` limits "
                + "(values are clamped to them and never moved against the advice), the target's cooldown, the value the advice "
                + "starts from equals the current setting, the host capacity check with the macOS guest limit, and no rollback "
                + "rejected that value. Pool counts are written with `settings set`; a pool mix uses `allocation apply`'s review "
                + "to pick both counts. A VM size is changed only by switching the pool to a template named in "
                + "`autotune.templates` whose vCPUs and memory equal the clamped advice, and only while the pool is stopped. "
                + "The controller's state, with the holdout, is saved before the write; if it cannot be saved nothing changes "
                + "(stateUnwritable). At most one change per run. Every change, skip, keep and rollback is recorded in `audit` with its reason "
                + "and evidence; a skip is recorded again only when its reason changes. Off, `run` exits 1 with disabled; "
                + "`--dry-run` reports what it would do whether on or off, and records and changes nothing.",
            writes: true,
            result: autotuneResult,
            errors: [AutotuneErrors.disabled, AutotuneErrors.busy, AutotuneErrors.stateUnreadable]
        )
    ]
}
