import Foundation

/// `tartelet tasks`: long-running operations the app is still carrying out.
public extension ControlCommands {
    /// How many finished operations `tasks --all` lists, newest last among the finished ones.
    static let finishedTaskRetention = 20

    enum TaskErrors {
        public static let notFound = ControlErrorCode(
            "notFound", .usage, "No operation has that id. `tartelet tasks --all` lists recent finished operations."
        )
        public static let storeUnreadable = ControlErrorCode(
            "storeUnreadable", .internalError, "The slots files that name a plan generation could not be read."
        )
    }

    internal static let tasks: [ControlCommand] = [
        ControlCommand(
            ["tasks"],
            flags: [
                ControlFlag.bool("--all", summary: "Also list the most recent finished operations, up to \(finishedTaskRetention).")
            ],
            summary: "Long-running operations the app is still carrying out.",
            details: "Lists running operations with id, kind, state and start time. `--all` also lists the most recent "
                + "finished operations, up to \(finishedTaskRetention), with their outcome. Listing changes nothing. "
                + "A command that returns pending (exit 3) reports the operation id so a later `tasks status` can check it.",
            result: "{operations:[{id, kind, state, startedAt, outcome?}], finishedRetention}",
            errors: [TaskErrors.storeUnreadable]
        ),
        ControlCommand(
            ["tasks", "status"],
            arguments: ["ID"],
            summary: "One operation by the id a pending command reported.",
            details: "Returns that operation's id, kind, state, start time, and outcome once it has finished. "
                + "An unknown id exits 2 with notFound. Reading an operation changes nothing.",
            result: "{id, kind, state, startedAt, outcome?}",
            errors: [TaskErrors.notFound, TaskErrors.storeUnreadable]
        )
    ]
}
