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
        ControlErrorCode("forbidden", .forbidden, "The socket belongs to another user, or the caller has no grant."),
        readOnly
    ]

    static let readOnly = ControlErrorCode(
        "readOnly", .forbidden,
        "The caller is granted read-only access and asked for a write. Nothing was changed."
    )

    static func documented(_ command: ControlCommand) -> ControlCommand {
        var listed = command
        listed.resultSchema = result(for: command.name)
        listed.errorSchema = error
        if listed.writes, !listed.errors.contains(where: { $0.code == readOnly.code }) {
            listed.errors.append(readOnly)
        }
        return listed
    }

    static func result(for name: String) -> ControlJSONSchema {
        results[name] ?? .object(
            [:], required: [], additional: .allowed(true), description: "No result schema is documented for \(name)."
        )
    }

    private static let results: [String: ControlJSONSchema] = [
        "status": status,
        "pool start": poolChange,
        "pool stop": poolChange,
        "pool drain": poolChange,
        "capacity": capacity,
        "images list": imagesList,
        "vm list": vmList,
        "vm start": machineChange,
        "vm stop": machineChange,
        "vm exec": vmExec,
        "vm copy-file": vmCopyFile,
        "vm ip": vmIP,
        "vm wait": vmWait,
        "ssh-config": sshConfig,
        "vm add": vmAdd,
        "vm copy": vmCopy,
        "vm remove": vmRemove,
        "vm protect": vmProtect,
        "vm launcher": vmLauncher,
        "vm prune": vmPrune,
        "history": history,
        "version": version,
        "schema": schema,
        "help": help,
        "completion": completion,
        "slots": slots,
        "slots roles": roles,
        "slots role add": roles,
        "slots role remove": roles,
        "slots role restart": roles,
        "slots set": slots,
        "slots switch": slots,
        "slots drain": slots,
        "slots use": slots,
        "slots cancel": slots,
        "slots preset list": presets,
        "slots preset save": presets,
        "slots preset remove": presets,
        "settings get": settingsGet,
        "settings set": settingsSet,
        "auth status": authStatus,
        "auth set": authChange,
        "auth clear": authChange,
        "daemon start": daemonStart,
        "daemon stop": daemonStop,
        "mcp serve": mcpServe,
        "events": eventLine,
        "logs export": logsExport,
        "history import": historyImport,
        "allocation check": allocationCheck,
        "allocation apply": allocationApply,
        "tasks": tasks,
        "tasks status": tasksStatus,
        "analytics job": analyticsJob,
        "analytics host": analyticsHost,
        "analytics steps": analyticsSteps,
        "analytics tests": analyticsTests,
        "analytics report": analyticsReport,
        "analytics cache": analyticsCache,
        "analytics selective": analyticsSelective,
        "analytics snapshot": analyticsSnapshot,
        "analytics fleet": analyticsFleet,
        "analytics diagnose": analyticsDiagnose,
        "analytics autotune status": autotuneStatus,
        "analytics autotune enable": autotuneEnable,
        "analytics autotune disable": autotuneDisable,
        "analytics autotune run": autotuneRun,
        "audit": audit,
        "hooks list": hooksList,
        "hooks set": hooksSet,
        "hooks remove": hooksRemove,
        "hooks test": hooksTest,
        "layout check": layoutCheck,
        "layout plan": layoutPlan,
        "layout size": layoutSize
    ]

    static let mcpServe = ControlJSONSchema.object(
        [:],
        required: [],
        additional: .allowed(true),
        description: "mcp serve is CLI-only. It speaks MCP on stdin and stdout and does not return the CLI envelope."
    )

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
            "topic": .string(description: "A help topic that is not a command: `layout`."),
            "layout": layoutConvention,
            "commands": .array(.object(["name": .string(), "summary": .string()], required: ["name", "summary"])),
            "exits": .array(.object(["code": .integer(), "meaning": .string()], required: ["code", "meaning"]))
        ],
        required: ["text", "commands", "exits"]
    )

    static let completion = ControlJSONSchema.string(
        description: "A completion script for the named shell. Success prints that script on stdout, not a JSON envelope."
    )

    static let schema = ControlJSONSchema.object(
        [
            "protocol": .integer(),
            "envelope": .object([:], required: [], additional: .allowed(true)),
            "commands": .array(.object(
                [
                    "words": .array(.string()),
                    "arguments": .array(.string()),
                    "optionalArguments": .array(.string()),
                    "flags": .array(.object(
                        ["name": .string(), "summary": .string()],
                        required: ["name", "summary"],
                        additional: .allowed(true)
                    )),
                    "summary": .string(),
                    "resultSchema": .object([:], required: [], additional: .allowed(true)),
                    "errorSchema": .object([:], required: [], additional: .allowed(true)),
                    "errors": .array(.object(
                        ["code": .string(), "exit": .integer(), "when": .string()],
                        required: ["code", "exit", "when"]
                    ))
                ],
                required: ["words", "arguments", "flags", "summary", "resultSchema", "errorSchema", "errors"],
                additional: .allowed(true)
            )),
            "exits": .array(.object(["code": .integer(), "meaning": .string()], required: ["code", "meaning"])),
            "transportErrors": .array(.object(
                ["code": .string(), "exit": .integer(), "when": .string()],
                required: ["code", "exit", "when"]
            )),
            "hookReport": .object([:], required: [], additional: .allowed(true), description: "JSON Schema of a cache or selective-execution hook report."),
            "layout": layoutConvention
        ],
        required: ["protocol", "envelope", "commands", "exits", "transportErrors", "hookReport", "layout"]
    )
}
