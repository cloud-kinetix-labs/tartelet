import Foundation

extension ControlSchemas {
    static let vmAdd = ControlJSONSchema.object(
        [
            "machine": machine,
            "alreadyPresent": .bool(),
            "dryRun": .bool(),
            "hints": hints
        ],
        required: ["machine", "alreadyPresent", "dryRun"]
    )

    static let vmCopy = ControlJSONSchema.object(
        [
            "name": .string(),
            "ownership": .string(enum: ["persistentCopy"]),
            "source": .string(),
            "dryRun": .bool(),
            "hints": hints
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
            "os": .string(description: "The OS the VM was stated to run.", enum: ["darwin", "linux"]),
            "cpus": .integer(minimum: 1),
            "memoryGiB": .integer(minimum: 1),
            "dryRun": .bool()
        ],
        required: ["name", "start", "stop", "status", "cpus", "memoryGiB", "dryRun"]
    )

    static let orphanedClone = ControlJSONSchema.object(
        [
            "name": .string(),
            "pool": .string(enum: ["macOS", "linux"]),
            "reason": .string()
        ],
        required: ["name", "pool", "reason"]
    )

    static let failedClone = ControlJSONSchema.object(
        [
            "name": .string(),
            "pool": .string(enum: ["macOS", "linux"]),
            "reason": .string(),
            "message": .string()
        ],
        required: ["name", "pool", "reason", "message"]
    )

    static let vmPrune = ControlJSONSchema.object(
        [
            "dryRun": .bool(),
            "orphans": .array(orphanedClone),
            "deleted": .array(orphanedClone),
            "failed": .array(failedClone)
        ],
        required: ["dryRun", "orphans", "deleted", "failed"]
    )
}
