import Foundation

/// `tartelet layout check|plan`: this Mac's VM names against the recommended layout, read-only.
public extension ControlCommands {
    enum LayoutErrors {
        public static let reads = [
            ControlErrorCode("tartMissing", .refused, "Tart could not be found."),
            ControlErrorCode("libraryUnavailable", .refused, "A Tart library Tartelet reads could not be listed."),
            ControlErrorCode("unavailable", .refused, "A machine's size or state could not be read."),
            ControlErrorCode("storeUnreadable", .internalError, "The slots file that names roles could not be read.")
        ]
    }

    internal static let layout: [ControlCommand] = [
        ControlCommand(
            ["layout", "check"],
            summary: "This Mac's VM names against the recommended layout, the roles it lacks, and its macOS seats.",
            details: "Reads the same machines as `images list` and changes nothing. Names follow `<role>-<os>-<NN>` (role dev, ci or agt; "
                + "os mac or lnx). A name outside it, a missing dev VM or ci template, and more macOS VMs than the two a Mac runs are findings, "
                + "never a failure: the command ends 0. A runner clone is a per-job copy and is not judged. "
                + "`tartelet help layout` has the convention.",
            result: "{convention, follows, conforming:[name], nonConforming:[{name, system:darwin|linux|other, use, suggestion?}], "
                + "missing:[dev|ci], macOS:{seats, limit, overLimit, holders:[name]}}",
            errors: LayoutErrors.reads
        ),
        ControlCommand(
            ["layout", "plan"],
            flags: [dryRun],
            summary: "The renames and new VMs that would reach the minimal layout. Dry run only; it writes nothing.",
            details: "Needs `--dry-run`: there is no write mode yet, so the plan is only described. A rename is a step you take with Tart "
                + "and then `vm add`; `references` says what else names the old VM. An image nothing uses whose name says nothing, "
                + "such as a base image, is left alone. `create` lists the dev VM or ci template the Mac would still lack, on macOS "
                + "while a seat is free and on Linux after. `notes` flags a layout with several dev VMs, an over-limit macOS count, "
                + "or a VM left without a suggested name.",
            result: "{dryRun, nothingToDo, renames:[{from, to, references?}], create:[{name, role, system}], "
                + "macOS:{seats, limit, overLimit, holders:[name]}, notes:[text]}",
            errors: LayoutErrors.reads
        )
    ]
}
