import Foundation

/// `tartelet hooks list|set|remove|test`: host commands that run when a documented lifecycle event happens.
public extension ControlCommands {
    /// Seconds a hook may run before Tartelet stops it. A failure or timeout never changes pool or slots behaviour.
    static let hookTimeLimitSeconds = 30

    /// Event types a hook may be saved for.
    static let hookEvents = [
        "poolStarted",
        "poolStopped",
        "runnerFinished",
        "slotsGenerationSettled",
        "slotsGenerationBlocked"
    ]

    enum HookErrors {
        public static let unknownEvent = ControlErrorCode(
            "unknownEvent", .usage,
            "The event type is not one a hook can run for. Documented types: poolStarted, poolStopped, runnerFinished, "
                + "slotsGenerationSettled, slotsGenerationBlocked."
        )
        public static let notFound = ControlErrorCode(
            "notFound", .refused, "No hook is saved for that event. `tartelet hooks list` shows the saved hooks."
        )
        public static let unwritable = ControlErrorCode(
            "unwritable", .refused, "The hooks file could not be written. The previous hooks were left as they were."
        )
    }

    internal static let hooks: [ControlCommand] = [
        ControlCommand(
            ["hooks", "list"],
            summary: "Saved host hooks, their event types, commands, and last results.",
            details: "Each hook is one saved command for one documented event type. lastResult is the most recent run, "
                + "including `hooks test`. Secrets are never included. A read-only caller sees each hook's event and how its "
                + "last run ended, with the command and output shown as `[not shown to read-only callers]`.",
            result: "{hooks:[{event, command, lastResult?:{exit, durationMs, timedOut, output, finishedAt}}]}"
        ),
        ControlCommand(
            ["hooks", "set"],
            arguments: ["EVENT", "COMMAND"],
            summary: "Save a host command to run when EVENT happens.",
            details: "EVENT is one of poolStarted, poolStopped, runnerFinished, slotsGenerationSettled or "
                + "slotsGenerationBlocked. COMMAND is run with `/bin/sh -c` on the host. An unknown event type exits 2. "
                + "Each run lasts at most \(hookTimeLimitSeconds) seconds. A failing hook never changes pool or slots behaviour. "
                + "The command receives event details in TARTELET_HOOK_* environment variables. Secrets are never passed.",
            writes: true,
            result: "{event, command}",
            errors: [HookErrors.unknownEvent, HookErrors.unwritable]
        ),
        ControlCommand(
            ["hooks", "remove"],
            arguments: ["EVENT"],
            summary: "Remove the hook saved for EVENT.",
            details: "Removing a hook that is not set succeeds with exit 0. An unknown event type exits 2.",
            writes: true, destructive: true,
            result: "{event, removed}",
            errors: [HookErrors.unknownEvent, HookErrors.unwritable]
        ),
        ControlCommand(
            ["hooks", "test"],
            arguments: ["EVENT"],
            summary: "Run the hook saved for EVENT now and report its exit code and output.",
            details: "Runs the saved command immediately, with the same environment and \(hookTimeLimitSeconds)-second limit "
                + "as a live event. The reply reports exit, output, durationMs and timedOut. A missing hook exits 1. "
                + "An unknown event type exits 2. The hook's own failure is reported in the result; the command still exits 0.",
            writes: true, destructive: true,
            result: "{event, command, exit, output, durationMs, timedOut}",
            errors: [HookErrors.unknownEvent, HookErrors.notFound]
        )
    ]
}
