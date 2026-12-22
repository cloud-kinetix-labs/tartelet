import Foundation

extension ControlSchemas {
    static let secret = ControlJSONSchema.string(enum: ["set", "unset"])

    static let status = ControlJSONSchema.object(
        [
            "tartHome": .string(),
            "selectedLibrary": .string(),
            "startPoolsAtLaunch": .bool(),
            "launchAtLogin": .bool(description: "True when the headless daemon starts at login."),
            "highestStartPressure": .string(),
            "cpuOvercommit": .integer(),
            "keepAwakeHold": .bool(description: "True while Tartelet is keeping the Mac from idle sleep."),
            "answeringProcess": .string(
                description: "Whether the headless daemon or the menu-bar app answered.",
                enum: ["daemon", "menuBar"]
            ),
            "restoredPools": .bool(description: "True when this run restored runner pools after a login-time start."),
            "restoredPlan": .bool(description: "True when this run kept the saved slots plan in force after a login-time start."),
            "restoreBlocked": .array(
                .object(
                    [
                        "target": .string(),
                        "reasons": .array(.string())
                    ],
                    required: ["target", "reasons"]
                ),
                description: "Pools or the slots plan a login restore could not carry out, with reasons."
            ),
            "pools": .dictionary(pool),
            "places": .array(listingPlace, description: "Where work runs: the host first, then each pool's template as a VM."),
            "gitHub": gitHub
        ],
        required: [
            "selectedLibrary", "startPoolsAtLaunch", "launchAtLogin", "highestStartPressure", "cpuOvercommit", "keepAwakeHold",
            "answeringProcess", "restoredPools", "restoredPlan", "restoreBlocked", "pools", "places", "gitHub"
        ]
    )

    static let pool = ControlJSONSchema.object(
        [
            "template": .string(),
            "count": .integer(minimum: 0),
            "maximum": .integer(minimum: 0),
            "started": .bool(),
            "stopping": .bool(),
            "heldStarts": .dictionary(.array(.string())),
            "startRefusal": .string(),
            "configuration": .string(),
            "instruction": .string(),
            "sshLogin": secret,
            "runner": runner
        ],
        required: ["count", "maximum", "started", "stopping", "heldStarts", "configuration", "sshLogin", "runner"]
    )

    static let runner = ControlJSONSchema.object(
        [
            "name": .string(),
            "labels": .string(),
            "group": .string(),
            "disableDefaultLabels": .bool(),
            "disableUpdates": .bool()
        ],
        required: ["name", "labels", "group", "disableDefaultLabels", "disableUpdates"]
    )

    static let gitHub = ControlJSONSchema.object(
        [
            "scope": .string(),
            "organization": .string(),
            "owner": .string(),
            "repository": .string(),
            "appID": secret,
            "privateKey": secret
        ],
        required: ["scope", "appID", "privateKey"]
    )

    static let capacity = ControlJSONSchema.object(
        [
            "counts": .dictionary(.integer(minimum: 0)),
            "whatIf": .bool(),
            "maximum": .dictionary(.integer(minimum: 0)),
            "templates": .dictionary(template),
            "decision": decision,
            "firstExhausted": .string(),
            "linuxFit": linuxFit,
            "conditions": .array(.string()),
            "externalGuestCount": .integer(minimum: 0),
            "usage": .array(usage),
            "host": host,
            "places": .array(listingPlace, description: "Where work runs: the host first, then each guest running now."),
            "reservations": .array(reservation)
        ],
        required: [
            "counts", "whatIf", "maximum", "templates", "decision", "linuxFit", "conditions", "usage", "host", "places", "reservations"
        ]
    )

    static let template = ControlJSONSchema.object(
        ["name": .string(), "readable": .bool(), "spec": .spec],
        required: ["readable"]
    )

    static let decision = ControlJSONSchema.object(
        ["state": .string(enum: ["admit", "hold", "templateMissing"]), "reasons": .array(.string())],
        required: ["state", "reasons"]
    )

    static let linuxFit = ControlJSONSchema.object(
        [
            "state": .string(enum: ["fits", "macOSDoesNotFit", "templateMissing", "unknown"]),
            "count": .integer(minimum: 0),
            "limit": .string(),
            "reasons": .array(.string())
        ],
        required: ["state"]
    )

    static let usage = ControlJSONSchema.object(
        [
            "resource": .string(),
            "device": .string(),
            "roles": .array(.string()),
            "reserved": .integer(minimum: 0),
            "external": .integer(minimum: 0),
            "committed": .integer(minimum: 0),
            "proposed": .integer(minimum: 0),
            "available": .integer(minimum: 0),
            "remaining": .integer(),
            "blocksStart": .bool()
        ],
        required: ["resource", "reserved", "external", "committed", "proposed", "available", "remaining", "blocksStart"]
    )

    static let host = ControlJSONSchema.object(
        [
            "cpus": .integer(minimum: 0),
            "memoryBytes": .integer(minimum: 0),
            "memoryPressure": .string(),
            "highestStartPressure": .string(),
            "cpuOvercommit": .integer(),
            "swapUsedBytes": .integer(minimum: 0),
            "managedDirectory": .string(),
            "guestsKnown": .bool(),
            "guestsUnknownReason": .string(),
            "runningGuests": .array(capacityGuest),
            "storage": .array(storage)
        ],
        required: [
            "cpus", "memoryBytes", "memoryPressure", "highestStartPressure", "cpuOvercommit", "managedDirectory",
            "guestsKnown", "runningGuests", "storage"
        ]
    )

    static let capacityGuest = ControlJSONSchema.object(
        [
            "directory": .string(),
            "name": .string(),
            "spec": .spec,
            "writtenBytes": .integer(minimum: 0)
        ],
        required: ["directory", "spec"]
    )

    static let storage = ControlJSONSchema.object(
        [
            "role": .string(),
            "volume": .string(),
            "container": .string(),
            "containerFreeBytes": .integer(minimum: 0),
            "volumeAvailableBytes": .integer(minimum: 0)
        ],
        required: ["role", "volume", "container", "containerFreeBytes", "volumeAvailableBytes"]
    )

    static let reservation = ControlJSONSchema.object(
        ["name": .string(), "spec": .spec],
        required: ["name", "spec"]
    )

    static let staleReferences = ControlJSONSchema.array(
        .object(["name": .string(), "library": .string(), "fix": .string()], required: ["name", "library", "fix"]),
        description: "Saved VMs in unavailable libraries. Each fix explains how to forget only the reference or why removal is blocked."
    )

    static let imagesList = ControlJSONSchema.object(
        [
            "selectedLibrary": .string(),
            "machines": .array(image, description: "The local machines only."),
            "places": .array(image, description: "Where work runs: the host first (use host), then each machine, each with `where`."),
            "staleReferences": staleReferences
        ],
        required: ["selectedLibrary", "machines", "places", "staleReferences"]
    )

    static let image = ControlJSONSchema(oneOf: [image(readable: true), image(readable: false)])

    private static func image(readable: Bool) -> ControlJSONSchema {
        var fields: [String: ControlJSONSchema] = [
            "where": readable ? where_ : .string(enum: ["vm"]),
            "name": .string(),
            "library": .string(),
            "system": .string(enum: readable ? ["darwin", "linux", "other"] : ["unreadable"]),
            "state": .string(),
            "protected": .bool(),
            "use": .string(enum: ["host", "poolTemplate", "slotsRole", "manualVM", "runnerClone", "unused"])
        ]
        if readable {
            fields["cpus"] = .integer(minimum: 0)
            fields["memoryBytes"] = .integer(minimum: 0)
        }
        return .object(fields, required: fields.keys.filter { $0 != "library" }.sorted())
    }

    static let vmList = ControlJSONSchema.object(
        [
            "selectedLibrary": .string(),
            "machines": .array(machine),
            "otherGuests": .array(listedGuest),
            "hiddenByLauncher": .array(hidden),
            "storeProblem": .string()
        ],
        required: ["selectedLibrary", "machines", "otherGuests", "hiddenByLauncher"]
    )

    static let machine = ControlJSONSchema.object(
        [
            "name": .string(),
            "library": .string(),
            "ownership": .string(enum: ["external", "persistentCopy", "launcher"]),
            "state": .string(),
            "stateDetail": .string(),
            "inSelectedLibrary": .bool(),
            "protected": .bool(),
            "spec": .spec,
            "available": .array(.string(enum: ["open", "start", "shutDown"])),
            "unavailable": .dictionary(.string())
        ],
        required: ["name", "ownership", "state", "inSelectedLibrary", "protected", "available", "unavailable"]
    )

    static let listedGuest = ControlJSONSchema.object(
        ["name": .string(), "directory": .string(), "spec": .spec],
        required: ["directory", "spec"]
    )

    static let hidden = ControlJSONSchema.object(
        ["name": .string(), "library": .string(), "launcher": .string(), "note": .string()],
        required: ["name", "library", "launcher", "note"]
    )

    static let history = ControlJSONSchema.object(
        [
            "state": .string(),
            "stateDetail": .string(),
            "importing": .bool(),
            "storageProblem": .string(),
            "lastImport": .string(),
            "coverage": interval,
            "repositories": .array(.string()),
            "pools": .dictionary(historyPool),
            "gaps": .array(gap),
            "resources": resources
        ],
        required: ["state", "importing", "repositories", "pools", "gaps"]
    )

    static let interval = ControlJSONSchema.object(
        ["start": .string(), "end": .string()],
        required: ["start", "end"]
    )

    static let historyPool = ControlJSONSchema.object(
        [
            "jobs": .integer(minimum: 0),
            "runnerSeconds": .number(),
            "medianDelaySeconds": .number(),
            "p90DelaySeconds": .number(),
            "outcomes": .dictionary(.integer(minimum: 0)),
            "cancelledAfterAssignment": .integer(minimum: 0),
            "cancelledSeconds": .number(),
            "ranHere": .integer(minimum: 0),
            "availability": availability
        ],
        required: ["jobs", "runnerSeconds", "outcomes", "cancelledAfterAssignment", "cancelledSeconds", "ranHere"]
    )

    static let availability = ControlJSONSchema.object(
        [
            "onlineSeconds": .number(),
            "offlineSeconds": .number(),
            "guestSeconds": .number(),
            "provisioningSeconds": .number(),
            "cleanupSeconds": .number(),
            "heldSeconds": .number(),
            "discontinuities": .integer(minimum: 0),
            "guestStarts": .integer(minimum: 0),
            "runnerLaunches": .integer(minimum: 0),
            "unconfirmedLaunches": .integer(minimum: 0),
            "cloneFailures": .integer(minimum: 0),
            "deleteFailures": .integer(minimum: 0),
            "medianProvisioningSeconds": .number(),
            "medianReadinessSeconds": .number(),
            "medianRecycleSeconds": .number()
        ],
        required: [
            "onlineSeconds", "offlineSeconds", "guestSeconds", "provisioningSeconds", "cleanupSeconds", "heldSeconds",
            "discontinuities", "guestStarts", "runnerLaunches", "unconfirmedLaunches", "cloneFailures", "deleteFailures"
        ]
    )

    static let gap = ControlJSONSchema.object(
        [
            "kind": .string(),
            "repository": .string(),
            "pool": .string(),
            "count": .integer(),
            "seconds": .number(),
            "since": .string(),
            "detail": .string()
        ],
        required: ["kind"]
    )

    static let resources = ControlJSONSchema.object(
        [
            "samples": .integer(minimum: 0),
            "first": .string(),
            "last": .string(),
            "worstPressure": .string(),
            "swapPeakBytes": .integer(minimum: 0),
            "swapUnreadSamples": .integer(minimum: 0),
            "cloneGrowthPeakBytes": .dictionary(.integer(minimum: 0)),
            "unmeasuredClones": .integer(minimum: 0)
        ],
        required: ["samples", "first", "last", "worstPressure", "swapUnreadSamples", "cloneGrowthPeakBytes", "unmeasuredClones"]
    )
}
