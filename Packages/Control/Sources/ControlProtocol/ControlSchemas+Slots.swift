import Foundation

extension ControlSchemas {
    static let machineChange = ControlJSONSchema.object(
        ["name": .string(), "action": .string(enum: ["start", "stop"]), "state": .string()],
        required: ["name", "action", "state"]
    )

    static let vmExec = ControlJSONSchema.object(
        [
            "vm": .string(),
            "exitCode": .integer(),
            "stdout": .string(),
            "stderr": .string(),
            "stdoutTruncated": .bool(),
            "stderrTruncated": .bool()
        ],
        required: ["vm", "exitCode", "stdout", "stderr", "stdoutTruncated", "stderrTruncated"]
    )

    static let slots = ControlJSONSchema.object(
        [
            "seats": .object(["macOS": .integer(minimum: 0)], required: ["macOS"]),
            "plan": plan,
            "settledGeneration": .integer(minimum: 0),
            "actual": actual,
            "places": .array(listingPlace, description: "Where work runs: the host first, then each slots role VM."),
            "state": .string(enum: ["settled", "pending", "blocked"]),
            "steps": .array(step),
            "blocked": .array(block),
            "notes": .array(.string()),
            "directory": .string(),
            "dryRun": .bool(),
            "id": .string(description: "The operation carrying this plan out, when a write started one.")
        ],
        required: ["seats", "settledGeneration", "actual", "places", "state", "steps", "blocked", "notes", "directory", "dryRun"]
    )

    static let plan = ControlJSONSchema.object(
        [
            "generation": .integer(minimum: 0),
            "pool": .integer(minimum: 0),
            "vms": .array(.string()),
            "updatedAt": .string()
        ],
        required: ["generation", "pool", "vms", "updatedAt"]
    )

    static let actual = ControlJSONSchema.object(
        [
            "pool": .object(
                [
                    "running": .integer(minimum: 0),
                    "starting": .integer(minimum: 0),
                    "busy": .integer(minimum: 0),
                    "appliedGeneration": .integer(minimum: 0),
                    "reportAgeSeconds": .integer()
                ],
                required: ["running", "starting", "busy", "appliedGeneration", "reportAgeSeconds"]
            ),
            "poolReport": .string(enum: ["missing", "unreadable", "stale", "fresh"]),
            "vms": .array(.object(
                [
                    "name": .string(), "state": .string(), "inPlan": .bool(),
                    "restart": .bool(), "restartAttempts": .integer(minimum: 0)
                ],
                required: ["name", "state", "inPlan", "restart", "restartAttempts"]
            )),
            "ownPool": .integer(minimum: 0),
            "hostMacOSGuests": .integer(minimum: 0),
            "outsidePlan": .integer(minimum: 0)
        ],
        required: ["poolReport", "vms", "ownPool"]
    )

    static let step = ControlJSONSchema.object(
        [
            "action": .string(enum: ["stop", "start", "waitPool"]),
            "vm": .string(),
            "ready": .bool(),
            "detail": .string()
        ],
        required: ["action", "ready"]
    )

    static let block = ControlJSONSchema.object(
        ["code": .string(), "vm": .string(), "message": .string()],
        required: ["code", "message"]
    )

    static let roles = ControlJSONSchema.object(
        [
            "roles": .array(.object(
                [
                    "name": .string(),
                    "source": .string(enum: ["tart", "launcher"]),
                    "library": .string(),
                    "os": .string(),
                    "cpuCount": .integer(minimum: 0),
                    "memoryBytes": .integer(minimum: 0),
                    "state": .string(),
                    "inPlan": .bool(),
                    "restart": .bool()
                ],
                required: ["name", "source", "state", "inPlan", "restart"]
            )),
            "dryRun": .bool(),
            "hints": hints
        ],
        required: ["roles", "dryRun"]
    )

    static let presets = ControlJSONSchema.object(
        [
            "presets": .array(.object(
                [
                    "name": .string(),
                    "pool": .integer(minimum: 0),
                    "vms": .array(.string()),
                    "active": .bool()
                ],
                required: ["name", "pool", "vms", "active"]
            )),
            "dryRun": .bool()
        ],
        required: ["presets", "dryRun"]
    )
}
