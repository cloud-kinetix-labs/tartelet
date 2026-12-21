import Foundation

/// `tartelet vm add|copy|remove|protect|launcher|prune`: the Settings window's manual VM list, from the command line.
public extension ControlCommands {
    enum VMErrors {
        public static let notFound = ControlErrorCode(
            "notFound", .usage, "No manual VM, launcher VM or saved pool template has that name, as for `vm start`."
        )
        public static let ambiguous = ControlErrorCode(
            "ambiguous", .usage, "More than one manual VM has that name, so none was changed."
        )
        public static let duplicate = ControlErrorCode(
            "duplicate", .refused, "A manual VM or launcher VM of that name is already on the list with a different ownership."
        )
        public static let unknownMachine = ControlErrorCode(
            "unknownMachine", .refused, "Tart lists no machine of that name in the library, so nothing was added."
        )
        public static let invalidName = ControlErrorCode(
            "invalidName", .usage, "The name is not one Tart accepts, or it is a runner template or clone name."
        )
        public static let invalidLauncher = ControlErrorCode(
            "invalidLauncher", .refused, "A start, stop or status command is missing or blank, or the size is not usable."
        )
        public static let hiddenByLauncher = ControlErrorCode(
            "hiddenByLauncher", .refused, "A Tart machine a launcher VM runs is that launcher's row, not a second VM."
        )
        public static let protected = ControlErrorCode(
            "protected", .refused, "The VM is marked protected. `vm protect NAME off` clears the mark; nothing was removed."
        )
        public static let roleInPlan = ControlErrorCode(
            "roleInPlan", .refused, "The current slots plan gives this role a seat. Remove the seat first; nothing was removed."
        )
        public static let templateInUse = ControlErrorCode(
            "templateInUse", .refused, "A saved pool setting uses this machine as its template. Change the template first."
        )
        public static let notLauncher = ControlErrorCode(
            "notLauncher", .refused, "Launcher commands belong to a VM another tool runs. This name is a Tart machine."
        )
        public static let storeProblem = ControlErrorCode(
            "storeProblem", .internalError, "The saved manual VM list, launcher commands or protection marks could not be read or written."
        )
        public static let cancelled = ControlErrorCode(
            "cancelled", .refused, "The command stopped waiting before this ran, so nothing was changed."
        )
        public static let tartMissing = ControlErrorCode(
            "tartMissing", .refused, "Tart could not be found, so leftover runner clones could not be listed."
        )
        public static let libraryUnavailable = ControlErrorCode(
            "libraryUnavailable", .refused, "The selected Tart library could not be listed."
        )
        public static let unavailable = ControlErrorCode(
            "unavailable", .refused, "The selected Tart library could not be read."
        )
        public static let deleteFailed = ControlErrorCode(
            "deleteFailed", .refused,
            "Tart could not delete an orphaned runner clone; the error names the clone and any clones that were deleted."
        )
        public static let storeUnreadable = ControlErrorCode(
            "storeUnreadable", .internalError, "The slots file that names roles could not be read."
        )

        public static let writes = [
            notFound, ambiguous, duplicate, unknownMachine, invalidName, invalidLauncher, hiddenByLauncher,
            protected, roleInPlan, templateInUse, notLauncher, storeProblem, cancelled
        ]
        public static let reads = [notFound, ambiguous, notLauncher, storeProblem]
        public static let prune = [
            tartMissing, libraryUnavailable, unavailable, deleteFailed, storeProblem, storeUnreadable, cancelled
        ]
    }

    internal static let vmManagement: [ControlCommand] = [
        ControlCommand(
            ["vm", "add"],
            arguments: ["NAME"],
            flags: [
                ControlFlag("--library", value: "PATH", summary: "Tart library that holds the machine; the selected library when not given.", kind: .string),
                ControlFlag.bool("--launcher", summary: "Add a VM another tool runs, driven by saved start, stop and status commands."),
                ControlFlag("--start", value: "COMMAND", summary: "Start command of a launcher VM.", kind: .string),
                ControlFlag("--stop", value: "COMMAND", summary: "Stop command of a launcher VM.", kind: .string),
                ControlFlag("--status", value: "COMMAND", summary: "Status command of a launcher VM; its first word is running or stopped.", kind: .string),
                ControlFlag("--guest-name", value: "NAME", summary: "Guest name a launcher VM claims, such as a QEMU -name.", kind: .string),
                ControlFlag("--os", value: "OS", summary: "The OS a launcher VM runs, linux or macos. It reports other until stated.", kind: .string),
                ControlFlag("--cpus", value: "N", summary: "CPUs a launcher VM uses; 4 when not given.", limits: 1 ... 128),
                ControlFlag("--memory", value: "N", summary: "Memory of a launcher VM in GiB; 8 when not given.", limits: 1 ... 1_024),
                dryRun
            ],
            summary: "Add a manual VM: a Tart machine, or a VM another tool runs.",
            details: "The same add as the Settings window. A Tart machine is referenced and never cloned. "
                + "A launcher VM is saved with its commands and is not started. "
                + "Adding a VM that is already on the list with the same ownership succeeds and changes nothing. "
                + "A name that is already on the list with a different ownership is refused as a duplicate. "
                + "`--dry-run` reports the row that would be added and writes nothing. "
                + "A name outside the VM layout convention (`tartelet help layout`) is added anyway, with a `hints` entry that suggests a conforming one.",
            writes: true,
            result: "{machine:{name, library?, ownership, state, protected, ...}, alreadyPresent, dryRun, hints?:[text]}",
            errors: VMErrors.writes
        ),
        ControlCommand(
            ["vm", "copy"],
            arguments: ["NAME"],
            flags: [
                ControlFlag("--as", value: "NAME", summary: "Name of the new persistent copy. Required.", kind: .string),
                dryRun
            ],
            summary: "Create a persistent copy of a stopped machine in the selected library.",
            details: "The same copy as the Settings window: the source is only read, and the copy is stopped. "
                + "Repeating a copy whose name already exists is refused. `--dry-run` reports the copy that would be made. "
                + "A name outside the VM layout convention (`tartelet help layout`) is used anyway, with a `hints` entry that suggests a conforming one.",
            writes: true,
            result: "{name, ownership:persistentCopy, source, dryRun, hints?:[text]}",
            errors: VMErrors.writes
        ),
        ControlCommand(
            ["vm", "remove"],
            arguments: ["NAME"],
            flags: [dryRun],
            summary: "Remove a manual VM from Tartelet's list. The machine's files stay on disk.",
            details: "The same remove as the Settings window: the reference is forgotten and the machine is kept. "
                + "A protected VM, a slots role that holds a seat, a template a saved pool setting names, "
                + "and a Tart machine a launcher VM runs are refused. "
                + "Repeating a remove of a name that is not on the list is refused as notFound. "
                + "`--dry-run` reports what would be removed, or the same refusal, and changes nothing.",
            writes: true, destructive: true,
            result: "{name, ownership, files:kept, dryRun}",
            errors: VMErrors.writes
        ),
        ControlCommand(
            ["vm", "protect"],
            arguments: ["NAME"],
            optionalArguments: ["STATE"],
            flags: [dryRun],
            summary: "Mark a manual VM, launcher VM or template protected, clear the mark, or report it.",
            details: "STATE is `on` or `off`. With no STATE the current mark is reported and nothing is written. "
                + "Turning protection on for an already protected name, or off for an unprotected one, succeeds and changes nothing. "
                + "`--dry-run` reports the mark that would be saved.",
            writes: true,
            result: "{name, protected, dryRun}",
            errors: VMErrors.writes
        ),
        ControlCommand(
            ["vm", "launcher"],
            arguments: ["NAME"],
            flags: [
                ControlFlag("--start", value: "COMMAND", summary: "Replace the start command.", kind: .string),
                ControlFlag("--stop", value: "COMMAND", summary: "Replace the stop command.", kind: .string),
                ControlFlag("--status", value: "COMMAND", summary: "Replace the status command.", kind: .string),
                ControlFlag("--guest-name", value: "NAME", summary: "Replace the guest name; an empty value is not accepted.", kind: .string),
                ControlFlag("--os", value: "OS", summary: "State the OS the VM runs, linux or macos.", kind: .string),
                ControlFlag("--cpus", value: "N", summary: "Replace the CPU count.", limits: 1 ... 128),
                ControlFlag("--memory", value: "N", summary: "Replace the memory in GiB.", limits: 1 ... 1_024),
                dryRun
            ],
            summary: "Read or set the start, stop and status commands of a launcher VM.",
            details: "With no set flags the saved commands are returned. `vm start` and `vm stop` then use the saved commands. "
                + "`--dry-run` reports the commands that would be saved.",
            writes: true,
            result: "{name, start, stop, status, guestName?, os?, cpus, memoryGiB, dryRun}",
            errors: VMErrors.writes
        ),
        ControlCommand(
            ["vm", "prune"],
            flags: [dryRun],
            summary: "List or delete ephemeral runner clones Tartelet created and no longer owns.",
            details: "A leftover clone is a Tart machine in the selected library named `<template>-<n>` for a saved pool template, "
                + "when no running or starting runner owns it. Templates, manual VMs, slots role VMs, launcher VMs, persistent copies, "
                + "protected VMs, machines whose name is not `<template>-<n>`, and clones that Tart reports running or a runner owns are "
                + "never listed or deleted. Tartelet knows its clones by that name alone, so keep a machine you made by hand "
                + "under such a name with `vm protect`. "
                + "`--dry-run` lists each orphan with its name, pool and reason, and deletes nothing. "
                + "A later `vm prune` deletes exactly those clones and reports what was deleted. "
                + "When a delete fails the error names that clone and lists any clones that were deleted. "
                + "When nothing is orphaned the command succeeds and reports no changes.",
            writes: true, destructive: true,
            result: "{dryRun, orphans:[{name, pool, reason}], deleted:[{name, pool, reason}], failed:[{name, pool, reason, message}]}",
            errors: VMErrors.prune
        )
    ]
}
