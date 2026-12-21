import Foundation

/// `tartelet layout check|plan`: this Mac's VM names against the recommended layout, read-only.
public extension ControlCommands {
    enum LayoutErrors {
        public static let reads = [
            ControlErrorCode("tartMissing", .refused, "Tart could not be found."),
            ControlErrorCode("libraryUnavailable", .refused, "A Tart library Tartelet reads could not be listed."),
            ControlErrorCode("unavailable", .refused, "A machine's size or state could not be read."),
            ControlErrorCode("storeUnreadable", .internalError, "The slots file that names roles could not be read."),
            ControlErrorCode("projectUnreadable", .refused, "The folder given with --project could not be read.")
        ]
    }

    /// The traits `--needs` names, or nil when it was not given. `checkLayoutFlags` has already refused an unknown one.
    static func needsTraits(_ invocation: ControlInvocation) -> Set<VMLayout.Trait>? {
        guard let list = invocation.strings["--needs"]?.first else {
            return nil
        }
        return Set(list.split(separator: ",").compactMap { VMLayout.Trait(rawValue: String($0)) })
    }

    internal static func checkLayoutFlags(_ invocation: ControlInvocation) throws {
        let command = invocation.command
        if let os = invocation.strings["--os"]?.first, !["linux", "macos", "mac", "darwin"].contains(os.lowercased()) {
            throw ControlUsageError(message: "--os takes linux or macos, not \"\(os)\". Usage: tartelet \(command.usage)")
        }
        guard command.words.first == "layout" else {
            return
        }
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
        if let list = invocation.strings["--needs"]?.first {
            let names = list.split(separator: ",", omittingEmptySubsequences: false).map(String.init)
            if let unknown = names.first(where: { VMLayout.Trait(rawValue: $0) == nil }) {
                let known = VMLayout.Trait.allCases.map(\.rawValue).joined(separator: ", ")
                throw ControlUsageError(
                    message: "--needs does not know \"\(unknown)\". It takes a comma-separated list of: \(known). Usage: tartelet \(command.usage)"
                )
            }
        }
    }

    internal static let needsFlags: [ControlFlag] = [
        ControlFlag(
            "--needs", value: "TRAITS",
            summary: "What the project needs from the Mac, comma-separated: \(VMLayout.Trait.allCases.map(\.rawValue).joined(separator: ", ")). "
                + "Adds the stages that need the host.",
            kind: .string
        ),
        ControlFlag(
            "--project", value: "DIR",
            summary: "A project folder to read the traits from: entitlements, Info.plist usage strings, framework imports and signing scripts.",
            kind: .string
        )
    ]

    internal static let layout: [ControlCommand] = [
        ControlCommand(
            ["layout", "check"],
            flags: needsFlags,
            summary: "This Mac's VMs against the recommended layout, the roles it lacks, its macOS seats, and which stages need the host.",
            details: "Reads the same machines as `images list` and changes nothing. Names follow `<role>-<os>-<NN>` (role dev, ci, agt, run or qa; "
                + "os mac or lnx). A name outside it, a missing dev VM or ci template, and more macOS VMs than the two a Mac runs are findings, "
                + "never a failure: the command ends 0. A missing run or qa VM is not a finding. A run VM that is not protected or holds a slot role "
                + "is, with the fix. A runner clone is a per-job copy and is not judged; an image other machines are made from and a guest in a Tart "
                + "library Tartelet does not manage are listed but never named. `places` lists the host first and then each VM, each with `where` "
                + "(host or vm). With `--needs` or `--project`, `host` says per stage whether a VM can do it or the host must. "
                + "`tartelet help layout` has the convention.",
            result: "{convention, follows, staleReferences:[{name, library, fix}], "
                + "places:[{where:host|vm, name, system, state, role?, status, suggestion?, cpus?, memoryBytes?}], "
                + "conforming:[name], nonConforming:[{name, system, use, role?, suggestion?, assumedSystem?}], missing:[dev|ci], "
                + "problems:[{machine, problem, fix?}], macOS:{seats, limit, overLimit, holders:[name]}, "
                + "host?:{traits, evidence, notes:[text], stages:[{runsOn:host|vm, stage, reason, traits}], reserve?:{cpus, memoryGiB, reason}}}",
            errors: LayoutErrors.reads
        ),
        ControlCommand(
            ["layout", "plan"],
            flags: [dryRun] + needsFlags,
            summary: "The rows and new VMs that would reach the minimal layout. Dry run only; it writes nothing.",
            details: "Needs `--dry-run`: there is no write mode yet, so the plan is only described. A machine keeps its own name, because "
                + "other scripts and saved pool settings name it: a row takes the conventional name and points at the machine with "
                + "`--guest-name`, and `steps` are the commands. A protected VM nothing hands to a preset is a run VM, a macOS launcher VM "
                + "that holds a slot role and is not named for dev is a qa VM, and another VM in use is a dev VM. An image nothing uses whose name "
                + "says nothing, a golden image, a pool template of the wrong system and a guest in a library Tartelet does not manage are never offered a name. "
                + "`create` lists the dev VM or ci template the Mac would still lack, on macOS while a seat is free and on Linux after. "
                + "`notes` flags a layout with several dev VMs, an over-limit macOS count, or a VM left without a suggested name.",
            result: "{dryRun, nothingToDo, staleReferences:[{name, library, fix}], "
                + "places:[...as layout check], rows:[{machine, row, role, steps:[command], byHand:[text]}], "
                + "create:[{name, role, system}], problems:[{machine, problem, fix?}], macOS:{seats, limit, overLimit, holders:[name]}, notes:[text], "
                + "host?:{as layout check}}",
            errors: LayoutErrors.reads
        )
    ]
}
