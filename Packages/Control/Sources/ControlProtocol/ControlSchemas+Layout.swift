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

    /// One row of a listing that names where work runs: the host first, then each VM.
    static let where_ = ControlJSONSchema.string(
        description: "`host` for the Mac itself, bare metal with no VM; `vm` for a guest.", enum: ["host", "vm"]
    )

    static let layoutPlace = ControlJSONSchema.object(
        [
            "where": where_,
            "name": .string(),
            "system": .string(enum: ["darwin", "linux", "other"]),
            "state": .string(),
            "role": .string(enum: ["dev", "ci", "agt", "run", "qa"]),
            "status": .string(
                description: "host, conforming, row (wants a row with a conventional name), kept (named by a saved pool setting), "
                    + "image (a base or golden image, or a pool template of the wrong system), unmanaged (a library Tartelet does not manage), unnamed.",
                enum: ["host", "conforming", "row", "kept", "image", "unmanaged", "unnamed"]
            ),
            "suggestion": .string(description: "The conventional name of a row that points at this machine."),
            "cpus": .integer(minimum: 0),
            "memoryBytes": .integer(minimum: 0)
        ],
        required: ["where", "name", "system", "state", "status"]
    )

    /// One row of `status`, `capacity` and `slots`: the host first, then each VM, each saying where it runs.
    static let listingPlace = ControlJSONSchema.object(
        [
            "where": where_,
            "name": .string(),
            "system": .string(enum: ["darwin", "linux", "other"]),
            "state": .string(),
            "detail": .string(),
            "cpus": .integer(minimum: 0),
            "memoryBytes": .integer(minimum: 0)
        ],
        required: ["where", "name", "system", "state"]
    )

    static let layoutProblem = ControlJSONSchema.object(
        ["machine": .string(), "problem": .string(), "fix": .string()],
        required: ["machine", "problem"]
    )

    static let layoutHostNeeds = ControlJSONSchema.object(
        [
            "traits": .array(.string(enum: VMLayout.Trait.allCases.map(\.rawValue))),
            "evidence": .array(.string(), description: "Where each trait was found, when it was read from a project."),
            "notes": .array(.string(), description: "What could not be read from the project: a trait only that would show is missing."),
            "stages": .array(.object(
                [
                    "runsOn": where_,
                    "stage": .string(enum: VMLayout.Stage.allCases.map(\.rawValue)),
                    "reason": .string(),
                    "traits": .array(.string())
                ],
                required: ["runsOn", "stage", "reason", "traits"]
            )),
            "reserve": .object(
                ["cpus": .integer(minimum: 0), "memoryGiB": .integer(minimum: 0), "reason": .string()],
                required: ["cpus", "memoryGiB", "reason"],
                description: "What the Mac keeps free for the stages that run on it. Absent when no stage needs the host."
            )
        ],
        required: ["traits", "evidence", "notes", "stages"],
        description: "Per stage of the project, whether a VM can do it or the host must. Present with --needs or --project."
    )

    static let layoutCheck = ControlJSONSchema.object(
        [
            "staleReferences": staleReferences,
            "convention": .string(),
            "follows": .bool(description: "True when no name, role, problem or macOS count is a finding."),
            "places": .array(layoutPlace),
            "conforming": .array(.string()),
            "nonConforming": .array(.object(
                [
                    "name": .string(),
                    "system": .string(enum: ["darwin", "linux", "other"]),
                    "use": .string(enum: ["poolTemplate", "slotsRole", "manualVM", "runnerClone", "unused"]),
                    "role": .string(enum: ["dev", "ci", "agt", "run", "qa"]),
                    "suggestion": .string(
                        description: "A conforming name for a row that points at this machine; absent when its system is not known, "
                            + "or nothing uses it and its name says nothing about a role."
                    ),
                    "assumedSystem": .bool(description: "True when the system was taken for Linux because nobody declared a launcher VM's OS.")
                ],
                required: ["name", "system", "use"]
            )),
            "missing": .array(.string(enum: ["dev", "ci"]), description: "Roles with no VM playing them: dev, and a ci template. run and qa are never missing."),
            "problems": .array(layoutProblem),
            "macOS": layoutSeats,
            "guestsUnknownReason": .string(),
            "host": layoutHostNeeds
        ],
        required: ["staleReferences", "convention", "follows", "places", "conforming", "nonConforming", "missing", "problems", "macOS"]
    )

    static let layoutPlan = ControlJSONSchema.object(
        [
            "staleReferences": staleReferences,
            "dryRun": .bool(),
            "nothingToDo": .bool(),
            "places": .array(layoutPlace),
            "rows": .array(.object(
                [
                    "machine": .string(),
                    "row": .string(),
                    "role": .string(enum: ["dev", "ci", "agt", "run", "qa"]),
                    "steps": .array(.string()),
                    "byHand": .array(.string(), description: "What a person does or decides; the plan never unprotects or removes a protected VM.")
                ],
                required: ["machine", "row", "role", "steps", "byHand"]
            )),
            "create": .array(.object(
                ["name": .string(), "role": .string(enum: ["dev", "ci"]), "system": .string(enum: ["mac", "lnx"])],
                required: ["name", "role", "system"]
            )),
            "problems": .array(layoutProblem),
            "macOS": layoutSeats,
            "guestsUnknownReason": .string(),
            "notes": .array(.string()),
            "host": layoutHostNeeds
        ],
        required: ["staleReferences", "dryRun", "nothingToDo", "places", "rows", "create", "problems", "macOS", "notes"]
    )

    static let layoutConvention = ControlJSONSchema.object(
        [
            "name": .string(),
            "roles": .array(.object(["role": .string(), "summary": .string()], required: ["role", "summary"])),
            "systems": .array(.object(["code": .string(), "system": .string()], required: ["code", "system"])),
            "copies": .string(),
            "minimalLayout": .array(.string()),
            "macOSGuestLimit": .integer(minimum: 0),
            "host": .string(description: "The fifth place work can run, which is not a VM.")
        ],
        required: ["name", "roles", "systems", "copies", "minimalLayout", "macOSGuestLimit", "host"],
        description: "The recommended VM layout, as `tartelet help layout` prints it."
    )

    /// Added to a reply whose command was given a name outside the convention.
    static let hints = ControlJSONSchema.array(
        .string(), description: "Non-fatal hints, such as a conforming name for one outside the VM layout convention. Absent when there is none."
    )
}
