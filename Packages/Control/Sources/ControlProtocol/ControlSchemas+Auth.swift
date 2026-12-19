import Foundation

extension ControlSchemas {
    static let authCredential = ControlJSONSchema.object(
        [
            "state": .string(enum: ["set", "unset"]),
            "works": .bool(description: "Present only when the app can tell whether the stored credential works.")
        ],
        required: ["state"]
    )

    static let authStatus = ControlJSONSchema.object(
        ["credentials": .dictionary(authCredential, description: "Each credential, keyed by name. Never a value.")],
        required: ["credentials"]
    )

    static let authChange = ControlJSONSchema.object(
        [
            "credential": .string(),
            "state": .string(enum: ["set", "unset"])
        ],
        required: ["credential", "state"]
    )
}
