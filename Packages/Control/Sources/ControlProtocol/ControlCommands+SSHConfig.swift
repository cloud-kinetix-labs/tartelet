import Foundation

/// `tartelet ssh-config`: a stable SSH name for each manual and role VM. Passwords are never written.
public extension ControlCommands {
    enum SSHConfigErrors {
        public static let storeFailed = ControlErrorCode(
            "storeFailed", .internalError, "Tartelet's SSH configuration or the user's SSH configuration could not be read or written."
        )
        public static let tart = ControlErrorCode("tart", .refused, "The manual VM list could not be read.")
        public static let cancelled = ControlErrorCode(
            "cancelled", .refused, "The command stopped waiting before this ran, so nothing was changed."
        )

        public static let all = [storeFailed, tart, cancelled]
    }

    internal static let sshConfigResult =
        "{path, config, written, printed, hosts:[{name, state, address?, user?}], installed?, uninstalled?, userConfig?, backup?, include?}"

    internal static let sshConfig: [ControlCommand] = [
        ControlCommand(
            ["ssh-config"],
            flags: [
                ControlFlag.bool("--print", summary: "Print the SSH configuration entries and write nothing."),
                ControlFlag.bool("--install", summary: "Add one Include line to the user's SSH configuration, keeping a backup."),
                ControlFlag.bool("--uninstall", summary: "Remove that Include line and leave the rest of the user's SSH configuration unchanged.")
            ],
            summary: "Write SSH configuration that maps each manual and role VM name to its current address and guest username.",
            details: "`--print` reports the entries and writes nothing. Without flags, Tartelet writes its own SSH configuration "
                + "file and reports its path. Re-running the command updates addresses. Once that file exists, later owner "
                + "commands rewrite it so a changed address is kept current. A read-only caller never rewrites it. A stopped VM is "
                + "marked with a comment and has no Host block, so SSH cannot reach a stale address. `--install` adds one Include "
                + "line to the user's SSH configuration and keeps a backup of the previous file; running it again changes nothing. "
                + "`--uninstall` removes that Include line. Passwords and other secrets are never written. The guest username is "
                + "the saved pool login for that VM's system; the password is never included.",
            writes: true,
            result: sshConfigResult,
            errors: SSHConfigErrors.all
        )
    ]
}
