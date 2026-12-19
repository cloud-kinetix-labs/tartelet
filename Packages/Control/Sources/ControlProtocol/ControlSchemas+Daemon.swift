import Foundation

extension ControlSchemas {
    static let daemonStart = ControlJSONSchema.object(
        [
            "answeringProcess": .string(
                description: "The process that now owns the control socket.",
                enum: ["daemon"]
            ),
            "pid": .integer(description: "The daemon process ID.", minimum: 1)
        ],
        required: ["answeringProcess", "pid"]
    )

    static let daemonStop = ControlJSONSchema.object(
        ["stopped": .bool(description: "True once the daemon has been asked to drain pools and quit.")],
        required: ["stopped"]
    )
}
