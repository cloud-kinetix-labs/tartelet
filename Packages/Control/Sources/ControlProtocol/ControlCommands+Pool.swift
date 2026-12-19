import Foundation

/// `tartelet pool start|stop|drain`: the runner pools' lifecycle, without the menu bar.
public extension ControlCommands {
    enum PoolErrors {
        public static let notReady = ControlErrorCode(
            "notReady", .refused,
            "A pool with a saved count is missing a template, SSH login or GitHub App, or this Mac is served elsewhere. "
                + "`reasons` names each pool. Nothing was started."
        )
        public static let capacity = ControlErrorCode(
            "capacity", .refused, "The host cannot take the saved pool counts; `reasons` names why. Nothing was started."
        )
        public static let draining = ControlErrorCode(
            "draining", .refused, "A pool is draining, so it cannot start until it has stopped. Nothing was changed."
        )
        public static let refused = ControlErrorCode(
            "refused", .refused, "A pool refused to start, naming why. Nothing was started."
        )
        public static let unavailable = ControlErrorCode(
            "unavailable", .refused, "The host capacity reading could not be taken. Nothing was started."
        )
        public static let stillPending = ControlErrorCode(
            "stillPending", .pending,
            "--wait ended while the pool change was still being carried out. `id` is the operation. Not the app failing to answer, which is 75."
        )

        public static let start = [notReady, capacity, draining, refused, unavailable, stillPending]
        public static let stop = [stillPending]
        public static let drain = [stillPending]
    }

    internal static let poolWait = ControlFlag(
        "--wait", value: "S",
        summary: "Stay until the requested pool state is reached, for up to S seconds. Ends 3 when it is still pending; "
            + "an interrupted wait leaves the change to the app."
    )

    internal static let poolResult = "{action:start|stop|drain, state:started|stopped|draining, "
        + "pools:{macOS|linux:{started,stopping,count}}}"

    internal static let pool: [ControlCommand] = [
        ControlCommand(
            ["pool", "start"],
            flags: [poolWait],
            summary: "Start every runner pool that has a saved count.",
            details: "The same start as the menu bar, after the same readiness check. A pool already started is left as it is. "
                + "Refused when settings or credentials are missing, a pool is draining, or capacity refuses the saved counts; "
                + "a refused start changes nothing.",
            writes: true, result: poolResult, errors: PoolErrors.start
        ),
        ControlCommand(
            ["pool", "stop"],
            flags: [poolWait],
            summary: "Stop every runner pool now.",
            details: "Cancels replacement and deletes the clones this pool created. A pool already stopped is left as it is.",
            writes: true, destructive: true, result: poolResult, errors: PoolErrors.stop
        ),
        ControlCommand(
            ["pool", "drain"],
            flags: [poolWait],
            summary: "Stop taking new jobs and let running jobs finish.",
            details: "The same drain as the menu bar's Stop. Running jobs finish; no replacement starts. "
                + "A pool already draining or stopped is left as it is. --wait stays until every pool has stopped.",
            writes: true, destructive: true, result: poolResult, errors: PoolErrors.drain
        )
    ]
}
