import Foundation

extension ControlSchemas {
    static let settingValue = ControlJSONSchema(
        type: .union(["string", "integer", "boolean", "null"]),
        description: "A setting's JSON value. A secret is the string set or unset."
    )

    static let settingsGet = ControlJSONSchema.object(
        ["settings": .dictionary(settingValue, description: "Each requested setting, keyed by name.")],
        required: ["settings"]
    )

    static let settingsDiff = ControlJSONSchema.object(
        ["key": .string(), "old": settingValue, "new": settingValue],
        required: ["key", "old", "new"]
    )

    static let settingsSet = ControlJSONSchema.object(
        [
            "dryRun": .bool(),
            "changed": .bool(),
            "diff": .array(settingsDiff),
            "settings": .dictionary(settingValue)
        ],
        required: ["dryRun", "changed", "diff", "settings"]
    )
}
