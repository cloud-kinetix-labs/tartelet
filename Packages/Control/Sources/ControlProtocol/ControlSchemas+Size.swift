import Foundation

extension ControlSchemas {
    private static let sizeStep = ControlJSONSchema.object(
        ["command": .string(), "why": .string()], required: ["command", "why"]
    )

    static let layoutSize = ControlJSONSchema.object(
        [
            "dryRun": .bool(),
            "staleReferences": staleReferences,
            "basis": .string(enum: ["defaults", "history"]),
            "targetQueueP90Seconds": .integer(minimum: 1),
            "host": .object(
                [
                    "where": where_,
                    "cpus": .integer(minimum: 0),
                    "memoryGiB": .integer(minimum: 0),
                    "macOSSeatLimit": .integer(minimum: 0),
                    "cpuOvercommit": .integer(minimum: 0),
                    "memoryPressure": .string(enum: ["normal", "warning", "critical"]),
                    "swapUsedGiB": .integer(minimum: 0),
                    "guestVCPUs": .integer(minimum: 0),
                    "guestMemoryGiB": .integer(minimum: 0),
                    "macOSGuests": .integer(minimum: 0),
                    "overCommitted": .bool(),
                    "reasons": .array(.string())
                ],
                required: [
                    "where", "cpus", "memoryGiB", "macOSSeatLimit", "cpuOvercommit", "memoryPressure", "guestVCPUs", "guestMemoryGiB",
                    "macOSGuests", "overCommitted", "reasons"
                ]
            ),
            "budget": .object(
                [
                    "vcpus": .integer(minimum: 0),
                    "memoryGiB": .integer(minimum: 0),
                    "memoryCeilingGiB": .integer(minimum: 0),
                    "fixedVCPUs": .integer(minimum: 0),
                    "fixedMemoryGiB": .integer(minimum: 0),
                    "hostVCPUs": .integer(description: "Kept free on the host for the stages that run on it.", minimum: 0),
                    "hostMemoryGiB": .integer(description: "Kept free on the host for the stages that run on it.", minimum: 0)
                ],
                required: ["vcpus", "memoryGiB", "memoryCeilingGiB", "fixedVCPUs", "fixedMemoryGiB", "hostVCPUs", "hostMemoryGiB"]
            ),
            "shortfall": .object(
                [
                    "resource": .string(enum: ["memory", "cpu"]),
                    "unit": .string(enum: ["GiB", "vCPUs"]),
                    "needed": .integer(minimum: 0),
                    "available": .integer(description: "Negative when the guests outside this proposal already hold more than the ceiling."),
                    "toFree": .integer(minimum: 0),
                    "stop": .array(.object(["name": .string(), "amount": .integer(minimum: 0)], required: ["name", "amount"])),
                    "why": .string()
                ],
                required: ["resource", "unit", "needed", "available", "toFree", "stop", "why"],
                description: "Present when a dev VM at its floor beside one CI guest does not fit: nothing is proposed below a floor."
            ),
            "hostStages": layoutHostNeeds,
            "roles": .array(.object(
                [
                    "where": where_,
                    "role": .string(enum: ["dev", "ci", "agt"]),
                    "system": .string(enum: ["mac", "lnx"]),
                    "count": .integer(minimum: 0),
                    "vcpus": .integer(minimum: 0),
                    "memoryGiB": .integer(minimum: 0),
                    "existing": .array(.string()),
                    "note": .string()
                ],
                required: ["where", "role", "system", "count", "vcpus", "memoryGiB", "existing"]
            )),
            "seats": .object(
                [
                    "limit": .integer(minimum: 0),
                    "ciNight": .integer(minimum: 0),
                    "ciDay": .integer(minimum: 0),
                    "devSystem": .string(enum: ["mac", "lnx"])
                ],
                required: ["limit", "ciNight", "ciDay", "devSystem"]
            ),
            "presets": .array(.object(
                ["name": .string(), "pool": .integer(minimum: 0), "vms": .array(.string()), "when": .string()],
                required: ["name", "pool", "vms", "when"]
            )),
            "pools": .array(.object(
                [
                    "where": where_,
                    "pool": .string(enum: ["macOS", "linux"]),
                    "count": .integer(minimum: 0),
                    "currentCount": .integer(minimum: 0),
                    "maximum": .integer(minimum: 0),
                    "template": .string(),
                    "vcpus": .integer(minimum: 0),
                    "memoryGiB": .integer(minimum: 0),
                    "basis": .string(enum: ["defaults", "history"])
                ],
                required: ["where", "pool", "count", "currentCount", "maximum", "vcpus", "memoryGiB", "basis"]
            )),
            "autotune": .object(
                [
                    "macOSCount": .string(description: "MIN-MAX for `autotune.macOS.count`; absent when no macOS guest is proposed."),
                    "linuxCount": .string(description: "MIN-MAX for `autotune.linux.count`; absent when no Linux guest is proposed."),
                    "vcpus": .string(description: "MIN-MAX for `autotune.vcpus`."),
                    "memoryGiB": .string(description: "MIN-MAX for `autotune.memoryGiB`.")
                ],
                required: ["vcpus", "memoryGiB"]
            ),
            "defaults": .array(.object(
                ["name": .string(), "value": .string(), "reason": .string()], required: ["name", "value", "reason"]
            )),
            "figures": .array(.object(["name": .string(), "value": .string()], required: ["name", "value"])),
            "commands": .array(sizeStep),
            "next": .array(sizeStep),
            "notes": .array(.string())
        ],
        required: [
            "dryRun", "basis", "targetQueueP90Seconds", "host", "budget", "roles", "seats", "presets", "pools", "autotune", "defaults",
            "figures", "commands", "next", "notes", "staleReferences"
        ]
    )
}
