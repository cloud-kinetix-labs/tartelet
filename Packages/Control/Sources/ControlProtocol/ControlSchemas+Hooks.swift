import Foundation

extension ControlSchemas {
    static let hookLastResult = ControlJSONSchema.object(
        [
            "exit": .integer(),
            "durationMs": .integer(minimum: 0),
            "timedOut": .bool(),
            "output": .string(),
            "finishedAt": .string()
        ],
        required: ["exit", "durationMs", "timedOut", "output", "finishedAt"]
    )

    static let hook = ControlJSONSchema.object(
        [
            "event": .string(enum: ControlCommands.hookEvents),
            "command": .string(),
            "lastResult": hookLastResult
        ],
        required: ["event", "command"]
    )

    static let hooksList = ControlJSONSchema.object(
        ["hooks": .array(hook)],
        required: ["hooks"]
    )

    static let hooksSet = ControlJSONSchema.object(
        [
            "event": .string(enum: ControlCommands.hookEvents),
            "command": .string()
        ],
        required: ["event", "command"]
    )

    static let hooksRemove = ControlJSONSchema.object(
        [
            "event": .string(),
            "removed": .bool()
        ],
        required: ["event", "removed"]
    )

    static let hooksTest = ControlJSONSchema.object(
        [
            "event": .string(enum: ControlCommands.hookEvents),
            "command": .string(),
            "exit": .integer(),
            "output": .string(),
            "durationMs": .integer(minimum: 0),
            "timedOut": .bool()
        ],
        required: ["event", "command", "exit", "output", "durationMs", "timedOut"]
    )
}
