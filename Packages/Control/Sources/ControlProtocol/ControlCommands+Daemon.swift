import Foundation

/// `tartelet daemon start|stop`: the headless process that serves the same control socket as the menu-bar app.
public extension ControlCommands {
    enum DaemonErrors {
        public static let alreadyRunning = ControlErrorCode(
            "alreadyRunning", .refused,
            "The daemon or the menu-bar app already owns the control socket. The running process is left alone."
        )
        public static let launchFailed = ControlErrorCode(
            "launchFailed", .refused, "The headless daemon could not be started, or it did not serve the control socket in time."
        )
        public static let notDaemon = ControlErrorCode(
            "notDaemon", .refused, "The menu-bar app owns the control socket. `daemon stop` only stops the headless daemon."
        )
        public static let missingApp = ControlErrorCode(
            "missingApp", .refused, "This command is not inside Tartelet.app, so it cannot find the app binary to start as a daemon."
        )

        public static let start = [alreadyRunning, launchFailed, missingApp]
        public static let stop = [notDaemon]
    }

    internal static let daemonStartResult = "{answeringProcess:daemon, pid}"
    internal static let daemonStopResult = "{stopped}"

    internal static let daemon: [ControlCommand] = [
        ControlCommand(
            ["daemon", "start"],
            summary: "Start Tartelet as a headless daemon that serves the control socket.",
            details: "Starts Tartelet.app with `--daemon`, without the menu-bar UI, and waits until the control socket answers. "
                + "The daemon uses the same settings, Keychain credentials, runner pools and slots plan as the menu-bar app. "
                + "Refused when the daemon or the menu-bar app already owns `TARTELET_CONTROL_SOCKET`; the running process is left alone. "
                + "`tartelet status` then reports `answeringProcess` `daemon`.",
            writes: true, answeredLocally: true, result: daemonStartResult, errors: DaemonErrors.start
        ),
        ControlCommand(
            ["daemon", "stop"],
            summary: "Drain runner pools and stop the headless daemon.",
            details: "Asks the daemon to drain every started runner pool, then quit and release the control socket. "
                + "Afterwards CLI commands that need the socket exit 69. Refused with `notDaemon` when the menu-bar app is answering; "
                + "that app is left running. SIGTERM and SIGINT do the same drain-and-release.",
            writes: true, result: daemonStopResult, errors: DaemonErrors.stop
        )
    ]
}
