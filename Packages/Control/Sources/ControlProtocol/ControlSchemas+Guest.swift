import Foundation

extension ControlSchemas {
    static let vmIP = ControlJSONSchema.object(
        [
            "name": .string(),
            "address": .string()
        ],
        required: ["name", "address"]
    )

    static let vmWait = ControlJSONSchema.object(
        [
            "name": .string(),
            "state": .string(),
            "ssh": .bool()
        ],
        required: ["name", "state"]
    )
}
