import Foundation

extension ControlSchemas {
    static let operation = ControlJSONSchema.object(
        [
            "id": .string(description: "The operation id a pending command reported."),
            "kind": .string(description: "What the app is carrying out, such as slots, pool drain, or history import."),
            "state": .string(enum: ["running", "finished"]),
            "startedAt": .string(),
            "outcome": .string(
                description: "How a finished operation ended. Absent while it is still running.",
                enum: ["succeeded", "failed", "replaced"]
            )
        ],
        required: ["id", "kind", "state", "startedAt"]
    )

    static let tasks = ControlJSONSchema.object(
        [
            "operations": .array(operation),
            "finishedRetention": .integer(
                description: "The most finished operations `tasks --all` lists.",
                minimum: 1
            )
        ],
        required: ["operations", "finishedRetention"]
    )

    static let tasksStatus = operation
}
