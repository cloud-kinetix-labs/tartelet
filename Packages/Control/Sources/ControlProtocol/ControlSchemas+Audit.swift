import Foundation

extension ControlSchemas {
    static let auditCaller = ControlJSONSchema.object(
        [
            "pid": .integer(minimum: 0),
            "uid": .integer(minimum: 0),
            "name": .string()
        ],
        required: ["pid", "uid", "name"]
    )

    static let auditEntry = ControlJSONSchema.object(
        [
            "timestamp": .string(description: "ISO 8601 time the write finished."),
            "command": .string(description: "The write command, as `schema` names it."),
            "arguments": .array(.string(), description: "Non-secret arguments after the command words."),
            "caller": auditCaller,
            "outcome": .string(enum: ["ok", "refused"]),
            "errorCode": .string(description: "Present when the write was refused."),
            "generationBefore": .integer(description: "Plan generation before a slots write.", minimum: 0),
            "generationAfter": .integer(description: "Plan generation after a slots write.", minimum: 0)
        ],
        required: ["timestamp", "command", "arguments", "caller", "outcome"]
    )

    static let audit = ControlJSONSchema.object(
        [
            "entries": .array(auditEntry),
            "retention": .integer(
                description: "The documented maximum number of entries the app keeps.",
                minimum: 1
            )
        ],
        required: ["entries", "retention"]
    )
}
