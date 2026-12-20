import Foundation

extension ControlSchemas {
    static let layoutSeats = ControlJSONSchema.object(
        [
            "seats": .integer(minimum: 0),
            "limit": .integer(minimum: 0),
            "overLimit": .bool(),
            "holders": .array(.string())
        ],
        required: ["seats", "limit", "overLimit", "holders"]
    )

    static let layoutCheck = ControlJSONSchema.object(
        [
            "convention": .string(),
            "follows": .bool(description: "True when no name, role or macOS count is a finding."),
            "conforming": .array(.string()),
            "nonConforming": .array(.object(
                [
                    "name": .string(),
                    "system": .string(enum: ["darwin", "linux", "other"]),
                    "use": .string(enum: ["poolTemplate", "slotsRole", "manualVM", "runnerClone", "unused"]),
                    "suggestion": .string(
                        description: "A conforming name; absent when the VM's system is not known, "
                            + "or nothing uses it and its name says nothing about a role."
                    )
                ],
                required: ["name", "system", "use"]
            )),
            "missing": .array(.string(enum: ["dev", "ci"]), description: "Roles with no conforming VM: dev, and a ci template."),
            "macOS": layoutSeats
        ],
        required: ["convention", "follows", "conforming", "nonConforming", "missing", "macOS"]
    )

    static let layoutPlan = ControlJSONSchema.object(
        [
            "dryRun": .bool(),
            "nothingToDo": .bool(),
            "renames": .array(.object(
                ["from": .string(), "to": .string(), "references": .string()],
                required: ["from", "to"]
            )),
            "create": .array(.object(
                ["name": .string(), "role": .string(enum: ["dev", "ci"]), "system": .string(enum: ["mac", "lnx"])],
                required: ["name", "role", "system"]
            )),
            "macOS": layoutSeats,
            "notes": .array(.string())
        ],
        required: ["dryRun", "nothingToDo", "renames", "create", "macOS", "notes"]
    )

    static let layoutConvention = ControlJSONSchema.object(
        [
            "name": .string(),
            "roles": .array(.object(["role": .string(), "summary": .string()], required: ["role", "summary"])),
            "systems": .array(.object(["code": .string(), "system": .string()], required: ["code", "system"])),
            "copies": .string(),
            "minimalLayout": .array(.string()),
            "macOSGuestLimit": .integer(minimum: 0)
        ],
        required: ["name", "roles", "systems", "copies", "minimalLayout", "macOSGuestLimit"],
        description: "The recommended VM layout, as `tartelet help layout` prints it."
    )

    /// Added to a reply whose command was given a name outside the convention.
    static let hints = ControlJSONSchema.array(
        .string(), description: "Non-fatal hints, such as a conforming name for one outside the VM layout convention. Absent when there is none."
    )
}
