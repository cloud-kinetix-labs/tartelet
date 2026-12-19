import Foundation

extension ControlSchemas {
    static let nullableNumber = ControlJSONSchema(type: .union(["number", "null"]))
    static let nullableInteger = ControlJSONSchema(type: .union(["integer", "null"]))
    static let nullableString = ControlJSONSchema(type: .union(["string", "null"]))

    static let percentiles = ControlJSONSchema.object(
        [
            "p50": nullableNumber,
            "p90": nullableNumber,
            "p95": nullableNumber,
            "p99": nullableNumber
        ],
        required: ["p50", "p90", "p95", "p99"]
    )

    static let jobSample = ControlJSONSchema.object(
        [
            "timestamp": .string(),
            "cpuPercent": nullableNumber,
            "memoryUsedBytes": nullableInteger,
            "swapUsedBytes": nullableInteger,
            "diskReadBytes": nullableInteger,
            "diskWriteBytes": nullableInteger,
            "networkRxBytes": nullableInteger,
            "networkTxBytes": nullableInteger,
            "outOfMemory": .bool(),
            "vcpus": nullableInteger,
            "memoryBytes": nullableInteger
        ],
        required: [
            "timestamp", "cpuPercent", "memoryUsedBytes", "swapUsedBytes", "diskReadBytes", "diskWriteBytes",
            "networkRxBytes", "networkTxBytes", "outOfMemory", "vcpus", "memoryBytes"
        ]
    )

    static let analyticsJob = ControlJSONSchema.object(
        [
            "jobID": .integer(minimum: 0),
            "host": .string(),
            "pool": nullableString,
            "runner": nullableString,
            "sampleCount": .integer(minimum: 0),
            "coverage": nullableNumber,
            "intervalSeconds": .number(),
            "cpu": percentiles,
            "peakMemoryBytes": nullableInteger,
            "diskReadBytes": nullableInteger,
            "diskWriteBytes": nullableInteger,
            "networkRxBytes": nullableInteger,
            "networkTxBytes": nullableInteger,
            "outOfMemoryEvents": .array(.object(
                ["timestamp": .string(), "detail": .string()],
                required: ["timestamp", "detail"]
            )),
            "vm": .object(
                ["vcpus": nullableInteger, "memoryBytes": nullableInteger],
                required: ["vcpus", "memoryBytes"]
            ),
            "series": .array(jobSample)
        ],
        required: [
            "jobID", "host", "pool", "runner", "sampleCount", "coverage", "intervalSeconds", "cpu",
            "peakMemoryBytes", "diskReadBytes", "diskWriteBytes", "networkRxBytes", "networkTxBytes",
            "outOfMemoryEvents", "vm"
        ]
    )

    static let hostSample = ControlJSONSchema.object(
        [
            "timestamp": .string(),
            "utilization": nullableNumber,
            "idle": nullableNumber,
            "queueDepth": nullableInteger,
            "jobRunning": .bool()
        ],
        required: ["timestamp", "utilization", "idle", "queueDepth", "jobRunning"]
    )

    static let analyticsHost = ControlJSONSchema.object(
        [
            "host": .string(),
            "since": .string(),
            "intervalSeconds": .number(),
            "retentionSeconds": .number(),
            "sampleCount": .integer(minimum: 0),
            "utilization": percentiles,
            "idleSeconds": nullableNumber,
            "queueDepth": percentiles,
            "series": .array(hostSample)
        ],
        required: [
            "host", "since", "intervalSeconds", "retentionSeconds", "sampleCount",
            "utilization", "idleSeconds", "queueDepth", "series"
        ]
    )
}
