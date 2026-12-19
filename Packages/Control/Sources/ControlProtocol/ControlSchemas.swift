import Foundation

/// Machine-readable result schemas and the shared error schema, attached to every command in `tartelet schema`.
enum ControlSchemas {
    static let envelope = ControlJSONSchema.envelope
    static let error = ControlJSONSchema.error

    static let transportErrors: [ControlErrorCode] = [
        ControlErrorCode("usage", .usage, "The command line is not one this command accepts."),
        ControlErrorCode("not-running", .notRunning, "The app is not running, or is too old to have a control socket."),
        ControlErrorCode("internal", .internalError, "The command or the app hit an internal error."),
        ControlErrorCode("timed-out", .timedOut, "The app did not answer in time."),
        ControlErrorCode("forbidden", .forbidden, "The socket belongs to another user.")
    ]

    static func documented(_ command: ControlCommand) -> ControlCommand {
        var listed = command
        listed.resultSchema = result(for: command.name)
        listed.errorSchema = error
        listed.errors = command.errors + extraErrors(for: command.name).filter { extra in
            !command.errors.contains { $0.code == extra.code }
        }
        return listed
    }

    static func result(for name: String) -> ControlJSONSchema {
        results[name] ?? .object([:], required: [], additional: .allowed(true), description: "No result shape is documented for \(name).")
    }

    private static func extraErrors(for name: String) -> [ControlErrorCode] {
        switch name {
        case "capacity":
            [ControlErrorCode("unavailable", .refused, "The host capacity reading could not be taken.")]
        case "vm start":
            [
                ControlErrorCode("notFound", .usage, "No manual VM has that name."),
                ControlErrorCode("ambiguous", .usage, "More than one manual VM has that name."),
                ControlErrorCode("capacity", .refused, "The host cannot take the VM; reasons names why."),
                ControlErrorCode("inProgress", .refused, "The VM is already starting."),
                ControlErrorCode("refused", .refused, "The VM could not be started."),
                ControlErrorCode("cancelled", .refused, "The command stopped waiting before the start ran.")
            ]
        case "vm stop":
            [
                ControlErrorCode("notFound", .usage, "No manual VM has that name."),
                ControlErrorCode("ambiguous", .usage, "More than one manual VM has that name."),
                ControlErrorCode("stillRunning", .refused, "The stop request was delivered but the VM is still running."),
                ControlErrorCode("timedOut", .timedOut, "The stop command did not finish in time."),
                ControlErrorCode("refused", .refused, "The VM refused to shut down."),
                ControlErrorCode("cancelled", .refused, "The command stopped waiting before the stop ran.")
            ]
        default:
            []
        }
    }

    private static let results: [String: ControlJSONSchema] = [
        "status": status,
        "capacity": capacity,
        "vm list": vmList,
        "vm start": machineChange,
        "vm stop": machineChange,
        "vm exec": vmExec,
        "history": history,
        "version": version,
        "schema": schema,
        "help": help,
        "slots": slots,
        "slots roles": roles,
        "slots role add": roles,
        "slots role remove": roles,
        "slots set": slots,
        "slots switch": slots,
        "slots drain": slots,
        "slots use": slots,
        "slots cancel": slots,
        "slots preset list": presets,
        "slots preset save": presets,
        "slots preset remove": presets
    ]

    static let version = ControlJSONSchema.object(
        [
            "cli": .object(["version": .string(), "build": .string()], required: ["version", "build"]),
            "protocol": .integer(),
            "app": .app,
            "appProblem": .string()
        ],
        required: ["cli", "protocol"]
    )

    static let help = ControlJSONSchema.object(
        [
            "text": .string(description: "The human-readable help text."),
            "command": .string(),
            "commands": .array(.object(["name": .string(), "summary": .string()], required: ["name", "summary"])),
            "exits": .array(.object(["code": .integer(), "meaning": .string()], required: ["code", "meaning"]))
        ],
        required: ["text", "commands", "exits"]
    )

    static let schema = ControlJSONSchema.object(
        [
            "protocol": .integer(),
            "envelope": .object([:], required: [], additional: .allowed(true)),
            "commands": .array(.object([:], required: [], additional: .allowed(true))),
            "exits": .array(.object(["code": .integer(), "meaning": .string()], required: ["code", "meaning"])),
            "transportErrors": .array(.object(
                ["code": .string(), "exit": .integer(), "when": .string()],
                required: ["code", "exit", "when"]
            ))
        ],
        required: ["protocol", "envelope", "commands", "exits", "transportErrors"]
    )
}
