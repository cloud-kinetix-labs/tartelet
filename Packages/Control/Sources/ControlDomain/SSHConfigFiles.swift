import Foundation

/// Where Tartelet writes its SSH configuration, and which user file `--install` edits.
public struct SSHConfigFiles: Equatable, Sendable {
    /// Tartelet's own SSH configuration, rewritten by `ssh-config`.
    public var generated: URL
    /// The user's SSH configuration, usually `~/.ssh/config`.
    public var userConfig: URL
    /// The backup `--install` keeps of the user's previous SSH configuration.
    public var backup: URL

    public init(generated: URL, userConfig: URL, backup: URL) {
        self.generated = generated
        self.userConfig = userConfig
        self.backup = backup
    }

    /// The one Include line `--install` adds.
    public var includeLine: String {
        "Include \"\(generated.path(percentEncoded: false))\""
    }

    /// Production paths: Application Support for Tartelet's file, and the user's `~/.ssh`.
    public static func production(
        applicationSupport: URL,
        home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> Self {
        let ssh = home.appending(path: ".ssh", directoryHint: .isDirectory)
        return Self(
            generated: applicationSupport.appending(path: "ssh_config"),
            userConfig: ssh.appending(path: "config"),
            backup: ssh.appending(path: "config.tartelet-backup")
        )
    }
}
