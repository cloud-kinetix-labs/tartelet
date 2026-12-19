import Foundation

extension ControlSchemas {
    static let sshConfigHost = ControlJSONSchema.object(
        [
            "name": .string(),
            "state": .string(),
            "address": .string(description: "Present when the VM is running and Tart reports an address."),
            "user": .string(description: "The saved guest username for that VM's system. Never a password.")
        ],
        required: ["name", "state"]
    )

    static let sshConfig = ControlJSONSchema.object(
        [
            "path": .string(description: "Tartelet's own SSH configuration file."),
            "config": .string(description: "The SSH configuration entries. Passwords are never included."),
            "written": .bool(description: "True when Tartelet's own SSH configuration file was written."),
            "printed": .bool(description: "True when `--print` reported the entries and wrote nothing."),
            "hosts": .array(sshConfigHost),
            "installed": .bool(),
            "uninstalled": .bool(),
            "userConfig": .string(),
            "backup": .string(),
            "include": .string(description: "The one Include line added to the user's SSH configuration.")
        ],
        required: ["path", "config", "written", "printed", "hosts"]
    )
}
