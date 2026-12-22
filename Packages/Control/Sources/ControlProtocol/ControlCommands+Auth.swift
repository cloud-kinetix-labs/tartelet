import Foundation

/// `tartelet auth`: GitHub and runner-pool credentials, never their values.
public extension ControlCommands {
    enum AuthErrors {
        public static let notFound = ControlErrorCode(
            "notFound", .usage, "No credential has that name. `tartelet auth status` lists every name."
        )
        public static let emptyInput = ControlErrorCode(
            "emptyInput", .usage, "The secret from standard input or the environment variable was empty."
        )
        public static let invalidValue = ControlErrorCode(
            "invalidValue", .usage, "The value is not one the Settings window would store, such as a private key that is not RSA PEM."
        )
        public static let refused = ControlErrorCode(
            "refused", .refused, "The Settings window would not change this credential now: a pool or the template editor is running."
        )
        public static let storeFailed = ControlErrorCode(
            "storeFailed", .internalError, "The Keychain write or delete did not stick; the previous credential was left as it was."
        )

        public static let reads: [ControlErrorCode] = []
        public static let writes = [notFound, emptyInput, invalidValue, refused, storeFailed]
        public static let clears = [notFound, refused, storeFailed]
    }

    internal static let authStatusResult = "{credentials:{NAME:{state:set|unset, works?}}}"
    internal static let authChangeResult = "{credential, state:set|unset}"

    internal static let auth: [ControlCommand] = [
        ControlCommand(
            ["auth", "status"],
            summary: "Whether each GitHub and runner credential is set or unset.",
            details: "Reads the same Keychain stores the Settings window uses. Each credential is set or unset; "
                + "where the app can tell, works says whether a stored GitHub App ID and private key can sign. "
                + "No value or partial value is included. Names: gitHub.appID, gitHub.privateKey, "
                + "macOS.sshUsername, macOS.sshPassword, linux.sshUsername, linux.sshPassword.",
            result: authStatusResult, errors: AuthErrors.reads
        ),
        ControlCommand(
            ["auth", "set"],
            arguments: ["CREDENTIAL"],
            flags: [
                ControlFlag.bool("--stdin", summary: "Read the secret from standard input."),
                ControlFlag("--env", value: "NAME", summary: "Read the secret from the environment variable NAME.", kind: .string)
            ],
            summary: "Store one credential from standard input or from an environment variable.",
            details: "The secret is never taken from a command-line argument: pass `--stdin` or `--env NAME`. "
                + "One trailing line ending (LF, CRLF or CR) is stripped. Empty input exits 2 with emptyInput. "
                + "The value is written to the same Keychain store the Settings window uses, so `auth status`, "
                + "`tartelet status` and Settings agree. gitHub.privateKey is a Keychain password item like the others, "
                + "so it needs no keychain entitlement. While the login keychain is locked and nobody can unlock it, "
                + "the write fails with 70. Exit 0 on success, 2 on a usage error, 70 when the store fails.",
            writes: true, result: authChangeResult, errors: AuthErrors.writes
        ),
        ControlCommand(
            ["auth", "clear"],
            arguments: ["CREDENTIAL"],
            summary: "Remove one stored credential.",
            details: "Removes the value from the same Keychain store the Settings window uses. "
                + "Clearing a credential that is already unset succeeds with exit 0. "
                + "`auth status` and `tartelet status` then report it unset.",
            writes: true, destructive: true, result: authChangeResult, errors: AuthErrors.clears
        )
    ]
}
