import Foundation

extension ControlSchemas {
    static let eventLine = ControlJSONSchema.object(
        [
            "seq": .integer(description: "Monotonic sequence number. Absent on an eventsTruncated marker.", minimum: 1),
            "type": .string(description: "Event type, or eventsTruncated when --since is older than retained history."),
            "timestamp": .string(),
            "data": .object([:], required: [], additional: .allowed(true)),
            "oldestSeq": .integer(description: "Oldest retained seq, on an eventsTruncated line.", minimum: 1)
        ],
        required: ["type", "timestamp"],
        additional: .allowed(true),
        description: "One NDJSON line from `tartelet events`. Event lines carry seq; an eventsTruncated marker names oldestSeq."
    )

    static let logsExport = ControlJSONSchema.object(
        [
            "destination": .string(),
            "path": .string(),
            "bytes": .integer(minimum: 0),
            "logs": .string(),
            "entries": .array(.string())
        ],
        required: ["destination"]
    )

    static let historyImport = ControlJSONSchema.object(
        [
            "added": .integer(minimum: 0),
            "updated": .integer(minimum: 0),
            "jobs": .integer(minimum: 0),
            "state": .string(),
            "id": .string(description: "The operation that imported, or is still importing, job history.")
        ],
        required: ["added", "updated", "jobs", "state"]
    )

    static let allocationCheck = ControlJSONSchema.object(
        [
            "current": mix,
            "suggestion": suggestion,
            "reasons": .array(.string()),
            "comparisons": .array(comparison),
            "assumedAlwaysAvailable": .bool()
        ],
        required: ["current", "reasons", "comparisons", "assumedAlwaysAvailable"]
    )

    static let allocationApply = ControlJSONSchema.object(
        [
            "dryRun": .bool(),
            "changed": .bool(),
            "current": mix,
            "proposed": mix,
            "saved": .bool(),
            "reasons": .array(.string())
        ],
        required: ["dryRun", "changed", "current", "saved", "reasons"]
    )

    static let mix = ControlJSONSchema.object(
        ["macOS": .integer(minimum: 0), "linux": .integer(minimum: 0)],
        required: ["macOS", "linux"]
    )

    static let suggestion = ControlJSONSchema.object(
        [
            "proposed": mix,
            "currentTotalWait": .number(),
            "proposedTotalWait": .number()
        ],
        required: ["proposed", "currentTotalWait", "proposedTotalWait"]
    )

    static let comparison = ControlJSONSchema.object(
        [
            "pool": .string(),
            "window": .string(),
            "jobs": .integer(minimum: 0)
        ],
        required: ["pool", "window", "jobs"]
    )
}
