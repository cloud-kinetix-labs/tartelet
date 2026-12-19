import Foundation

extension ControlSchemas {
    static let poolChange = ControlJSONSchema.object(
        [
            "action": .string(enum: ["start", "stop", "drain"]),
            "state": .string(enum: ["started", "stopped", "draining"]),
            "pools": .dictionary(poolRuntime)
        ],
        required: ["action", "state", "pools"]
    )

    static let poolRuntime = ControlJSONSchema.object(
        [
            "started": .bool(),
            "stopping": .bool(),
            "count": .integer(minimum: 0)
        ],
        required: ["started", "stopping", "count"]
    )
}
