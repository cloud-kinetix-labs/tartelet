import Foundation

extension ControlSchemas {
    static let vmCopyFile = ControlJSONSchema.object(
        [
            "vm": .string(),
            "destination": .string(),
            "bytesCopied": .integer(minimum: 0)
        ],
        required: ["vm", "destination", "bytesCopied"]
    )
}
