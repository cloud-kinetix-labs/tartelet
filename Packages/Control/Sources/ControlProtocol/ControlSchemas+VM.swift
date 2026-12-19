import Foundation

extension ControlSchemas {
    static let vmAdd = ControlJSONSchema.object(
        [
            "machine": machine,
            "alreadyPresent": .bool(),
            "dryRun": .bool()
        ],
        required: ["machine", "alreadyPresent", "dryRun"]
    )

    static let vmCopy = ControlJSONSchema.object(
        [
            "name": .string(),
            "ownership": .string(enum: ["persistentCopy"]),
            "source": .string(),
            "dryRun": .bool()
        ],
        required: ["name", "ownership", "source", "dryRun"]
    )

    static let vmRemove = ControlJSONSchema.object(
        [
            "name": .string(),
            "ownership": .string(enum: ["external", "persistentCopy", "launcher"]),
            "files": .string(enum: ["kept"]),
            "dryRun": .bool()
        ],
        required: ["name", "ownership", "files", "dryRun"]
    )

    static let vmProtect = ControlJSONSchema.object(
        [
            "name": .string(),
            "protected": .bool(),
            "dryRun": .bool()
        ],
        required: ["name", "protected", "dryRun"]
    )

    static let vmLauncher = ControlJSONSchema.object(
        [
            "name": .string(),
            "start": .string(),
            "stop": .string(),
            "status": .string(),
            "guestName": .string(),
            "cpus": .integer(minimum: 1),
            "memoryGiB": .integer(minimum: 1),
            "dryRun": .bool()
        ],
        required: ["name", "start", "stop", "status", "cpus", "memoryGiB", "dryRun"]
    )
}
