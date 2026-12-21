import Foundation

/// `tartelet slots`: how the Mac's two macOS seats are split between an external runner pool and role VMs.
public extension ControlCommands {
    /// Every error code a slots command can end with. The app's codes and these are checked against each other in tests.
    enum SlotErrors {
        public static let invalidSplit = ControlErrorCode(
            "invalidSplit", .refused,
            "The split needs more macOS seats than the Mac has once Tartelet's own macOS runner pool is counted, names a VM "
                + "twice, or drains more seats than the pool has. A negative number never reaches the app: it is a usage error."
        )
        public static let notFound = ControlErrorCode(
            "notFound", .usage, "No role, preset or manual VM has that name, as for `vm start`."
        )
        public static let ambiguous = ControlErrorCode(
            "ambiguous", .usage, "More than one manual VM has that name, or a role of that name already exists for another VM."
        )
        public static let reservedName = ControlErrorCode("reservedName", .usage, "`pool` and `off` cannot name a role.")
        public static let invalidName = ControlErrorCode(
            "invalidName", .usage, "A preset name that is not up to 64 letters, digits, dots, dashes or underscores."
        )
        public static let roleInUse = ControlErrorCode("roleInUse", .refused, "The role has a seat in the plan.")
        public static let notMacOS = ControlErrorCode(
            "notMacOS", .refused, "The VM is not a macOS guest, or its system is unknown and --macos was not given."
        )
        public static let notManaged = ControlErrorCode("notManaged", .refused, "Tartelet cannot start and stop the VM itself.")
        public static let planPending = ControlErrorCode(
            "planPending", .refused, "Adding a running VM as a role while a plan is still carried out would stop it."
        )
        public static let seatOutsidePlan = ControlErrorCode(
            "seatOutsidePlan", .refused,
            "A macOS guest that is not the pool's, a role or Tartelet's own holds a seat the plan needs. Nothing is stopped."
        )
        public static let noPlan = ControlErrorCode("noPlan", .refused, "There is no plan yet to change or cancel.")
        public static let notInPlan = ControlErrorCode("notInPlan", .refused, "FROM has no seat in the plan.")
        public static let alreadyInPlan = ControlErrorCode("alreadyInPlan", .refused, "TO already has a seat in the plan.")
        public static let planChanged = ControlErrorCode(
            "planChanged", .refused, "Another write saved a new plan while this switch, drain or cancel was prepared; nothing was changed."
        )
        public static let generationConflict = ControlErrorCode(
            "generationConflict", .refused,
            "`--if-generation N` was given and the plan in force is no longer generation N. `generation` is the generation now in force; "
                + "nothing was changed. Re-read `tartelet slots` and decide again. Exit 1 is the conflict exit."
        )
        public static let planUnwritable = ControlErrorCode("planUnwritable", .internalError, "A file in the Slots folder could not be written.")
        public static let storeUnreadable = ControlErrorCode(
            "storeUnreadable", .internalError, "A file in the Slots folder could not be read; nothing was changed."
        )
        /// `--wait` only, decided by the command from what `slots` reports.
        public static let stillPending = ControlErrorCode(
            "stillPending", .pending,
            "--wait ended while the plan was still being carried out. `reasons` lists the steps left. `id` is the operation. Not the app failing to answer, which is 75."
        )
        public static let replaced = ControlErrorCode("replaced", .refused, "--wait only: a newer write replaced this plan before it settled.")
        /// `--wait` only: the plan is blocked when the wait ends, and the code is the first blocker's.
        public static let blockers: [ControlErrorCode] = [
            ControlErrorCode("stopRefused", .refused, "A role's stop was refused or it still runs; retried every minute, never forced."),
            ControlErrorCode("startFailed", .refused, "A role did not start; retried every minute."),
            ControlErrorCode("capacity", .refused, "The host's capacity check refused a role's start; retried every minute."),
            ControlErrorCode("poolNotReporting", .refused, "No external pool has written external-pool.json, so nothing is started."),
            ControlErrorCode("poolReportUnreadable", .refused, "external-pool.json cannot be read or has an unknown schema."),
            ControlErrorCode("hostUnreadable", .refused, "The host's macOS guests cannot be counted."),
            ControlErrorCode("ownPoolHoldsSeats", .refused, "Tartelet's own macOS runner pool was started and the plan no longer fits."),
            ControlErrorCode("vmUnavailable", .refused, "A role's state cannot be read."),
            ControlErrorCode("unknownRole", .refused, "The plan names a VM that is no longer a role."),
            ControlErrorCode(
                "restartLimit", .refused,
                "A role stopped unexpectedly and was not started again after the documented retry limit."
            )
        ]

        /// Every code above, so the app finds a code's exit here rather than keeping its own table.
        public static let all = [
            invalidSplit, notFound, ambiguous, reservedName, invalidName, roleInUse, notMacOS, notManaged, planPending,
            seatOutsidePlan, noPlan, notInPlan, alreadyInPlan, planChanged, generationConflict, planUnwritable, storeUnreadable,
            stillPending, replaced
        ] + blockers

        public static func exit(for code: String) -> ControlExit {
            all.first { $0.code == code }.flatMap { ControlExit(rawValue: $0.exit) } ?? .refused
        }

        static let reads = [storeUnreadable]
        static let planWrites = [invalidSplit, notFound, seatOutsidePlan, generationConflict, planUnwritable, storeUnreadable]
        static let waits = [stillPending, replaced, seatOutsidePlan] + blockers
    }

    internal static let dryRun = ControlFlag.bool("--dry-run", summary: "Show what would change, with its steps and refusals, and write nothing.")
    internal static let wait = ControlFlag(
        "--wait", value: "S",
        summary: "Re-read `slots` until the plan settles, for up to S seconds. Ends 3 when it is still pending; "
            + "an interrupted wait leaves the plan to the app."
    )
    internal static let ifGeneration = ControlFlag(
        "--if-generation", value: "N",
        summary: "Write only if the plan in force is still generation N, the generation last read. "
            + "A mismatch exits 1 with generationConflict and the current generation; nothing is changed. "
            + "0 means there is no plan yet. A negative or non-numeric N is a usage error."
    )

    /// A key marked `?` is left out when it has no value.
    internal static let slotsResult = "{seats:{macOS}, plan?:{generation,pool,vms,updatedAt}, settledGeneration, "
        + "actual:{pool?:{running,starting,busy,appliedGeneration,reportAgeSeconds}, poolReport:missing|unreadable|stale|fresh, "
        + "vms:[{name,state,inPlan,restart,restartAttempts}], ownPool, hostMacOSGuests?, outsidePlan?}, state:settled|pending|blocked, "
        + "steps:[{action:stop|start|waitPool, vm?, ready, detail?}], blocked:[{code, vm?, message}], notes, directory, dryRun}"

    internal static let slots: [ControlCommand] = [
        ControlCommand(
            ["slots"],
            summary: "The macOS seats: the plan, what runs, and what is pending or blocked.",
            details: "Reads Slots/plan.json, the external pool's Slots/external-pool.json and the host. Changes nothing.",
            result: slotsResult, errors: SlotErrors.reads
        ),
        ControlCommand(
            ["slots", "roles"],
            summary: "VMs tagged as slot roles, with their source, system and size.",
            result: "{roles:[{name, source:tart|launcher, library?, os?, cpuCount?, memoryBytes?, state, inPlan, restart}], dryRun}",
            errors: SlotErrors.reads
        ),
        ControlCommand(
            ["slots", "role", "add"],
            arguments: ["NAME"],
            flags: [
                ControlFlag.bool("--macos", summary: "Declare a VM whose system Tartelet cannot read, such as a launcher VM, a macOS guest."),
                dryRun, ifGeneration
            ],
            summary: "Tag a macOS manual VM or launcher VM as a role, so a plan can give it a seat.",
            details: "Starts and stops nothing. A name outside the VM layout convention (`tartelet help layout`) is tagged anyway, "
                + "with a `hints` entry that suggests a conforming one.",
            writes: true, result: "as `slots roles`, plus hints?:[text]",
            errors: [SlotErrors.notFound, SlotErrors.ambiguous, SlotErrors.reservedName, SlotErrors.notMacOS,
                     SlotErrors.notManaged, SlotErrors.planPending, SlotErrors.generationConflict, SlotErrors.planUnwritable,
                     SlotErrors.storeUnreadable]
        ),
        ControlCommand(
            ["slots", "role", "remove"],
            arguments: ["NAME"],
            flags: [dryRun, ifGeneration],
            summary: "Untag a role. Refused while the plan gives it a seat.",
            writes: true, destructive: true, result: "as `slots roles`",
            errors: [SlotErrors.notFound, SlotErrors.roleInUse, SlotErrors.generationConflict, SlotErrors.planUnwritable,
                     SlotErrors.storeUnreadable]
        ),
        ControlCommand(
            ["slots", "role", "restart"],
            arguments: ["NAME"],
            flags: [
                ControlFlag.bool("--on", summary: "Restart this role after an unexpected stop, while the plan gives it a seat."),
                ControlFlag.bool("--off", summary: "Leave this role stopped after an unexpected stop. The default."),
                dryRun, ifGeneration
            ],
            summary: "Turn restarting a role after an unexpected stop on or off. Off by default.",
            details: "A restart happens only while the current plan gives that role a seat, waits "
                + "\(Int(60)) seconds, and stops after 3 attempts. The attempts carry over a restart that succeeds and "
                + "start over only after the role stayed running for 10 minutes. A stop asked for by `vm stop`, a slots switch, "
                + "or `slots drain` never causes a restart. Each attempt is reported in `slots` and in `events` as slotsRoleRestart.",
            writes: true, result: "as `slots roles`",
            errors: [SlotErrors.notFound, SlotErrors.generationConflict, SlotErrors.planUnwritable, SlotErrors.storeUnreadable]
        ),
        ControlCommand(
            ["slots", "set"],
            flags: [
                ControlFlag("--pool", value: "N", summary: "Seats for the external pool. Required."),
                ControlFlag("--vm", value: "NAME", summary: "A role that gets a seat; give it once per role.", kind: .string, repeatable: true),
                dryRun, wait, ifGeneration
            ],
            summary: "Set the whole split as a new plan.",
            details: "Returns once the plan is saved. Running jobs always finish; the app stops and starts only roles.",
            writes: true, result: slotsResult, errors: SlotErrors.planWrites + SlotErrors.waits
        ),
        ControlCommand(
            ["slots", "switch"],
            arguments: ["FROM", "TO"],
            flags: [dryRun, wait, ifGeneration],
            summary: "Move one seat: FROM and TO are `pool`, `off` or a role, as in `switch pool qa-1`.",
            writes: true, result: slotsResult,
            errors: SlotErrors.planWrites + [SlotErrors.noPlan, SlotErrors.notInPlan, SlotErrors.alreadyInPlan, SlotErrors.planChanged]
                + SlotErrors.waits
        ),
        ControlCommand(
            ["slots", "drain"],
            flags: [
                ControlFlag("--seats", value: "N", summary: "Seats to take from the pool; all of them when not given."),
                dryRun, wait, ifGeneration
            ],
            summary: "Turn the pool's seats off. Running jobs finish; no new guest starts.",
            writes: true, destructive: true, result: slotsResult,
            errors: SlotErrors.planWrites + [SlotErrors.noPlan, SlotErrors.planChanged] + SlotErrors.waits
        ),
        ControlCommand(
            ["slots", "use"],
            arguments: ["PRESET"],
            flags: [dryRun, wait, ifGeneration],
            summary: "Apply a saved preset as a new plan.",
            writes: true, result: slotsResult, errors: SlotErrors.planWrites + SlotErrors.waits
        ),
        ControlCommand(
            ["slots", "cancel"],
            flags: [dryRun, wait, ifGeneration],
            summary: "Withdraw a pending switch: the plan becomes what runs now, as a new generation.",
            details: "A VM already asked to shut down is left out. Writes nothing when the plan has settled.",
            writes: true, result: slotsResult,
            errors: [SlotErrors.noPlan, SlotErrors.invalidSplit, SlotErrors.planChanged, SlotErrors.generationConflict,
                     SlotErrors.planUnwritable, SlotErrors.storeUnreadable] + SlotErrors.waits
        ),
        ControlCommand(
            ["slots", "preset", "list"],
            summary: "Saved presets, and which one matches the plan.",
            result: "{presets:[{name, pool, vms, active}], dryRun}", errors: SlotErrors.reads
        ),
        ControlCommand(
            ["slots", "preset", "save"],
            arguments: ["NAME"],
            flags: [
                ControlFlag("--pool", value: "N", summary: "Seats for the external pool; 0 when only --vm is given."),
                ControlFlag("--vm", value: "NAME", summary: "A role that gets a seat; give it once per role.", kind: .string, repeatable: true),
                dryRun, ifGeneration
            ],
            summary: "Save a split under a name without applying it. With no flags it saves the current plan.",
            writes: true, result: "as `slots preset list`",
            errors: [SlotErrors.invalidName, SlotErrors.invalidSplit, SlotErrors.notFound, SlotErrors.noPlan,
                     SlotErrors.generationConflict, SlotErrors.planUnwritable, SlotErrors.storeUnreadable]
        ),
        ControlCommand(
            ["slots", "preset", "remove"],
            arguments: ["NAME"],
            flags: [dryRun, ifGeneration],
            summary: "Delete a preset.",
            writes: true, destructive: true, result: "as `slots preset list`",
            errors: [SlotErrors.notFound, SlotErrors.generationConflict, SlotErrors.planUnwritable, SlotErrors.storeUnreadable]
        )
    ]
}
