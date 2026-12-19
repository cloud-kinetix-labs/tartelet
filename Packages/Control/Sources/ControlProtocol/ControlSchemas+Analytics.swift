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

    static let durationPair = ControlJSONSchema.object(
        ["p50": nullableNumber, "p90": nullableNumber],
        required: ["p50", "p90"]
    )

    static let waitPartSummary = ControlJSONSchema.object(
        [
            "totalSeconds": .number(),
            "p50": nullableNumber,
            "p90": nullableNumber,
            "unknown": .integer(minimum: 0)
        ],
        required: ["totalSeconds", "p50", "p90", "unknown"]
    )

    static let poolWait = ControlJSONSchema.object(
        [
            "jobs": .integer(minimum: 0),
            "upstream": waitPartSummary,
            "queue": waitPartSummary,
            "provisioning": waitPartSummary
        ],
        required: ["jobs", "upstream", "queue", "provisioning"]
    )

    static let analyticsFilters = ControlJSONSchema.object(
        [
            "repo": nullableString,
            "workflow": nullableString,
            "jobName": nullableString,
            "since": nullableString
        ],
        required: ["repo", "workflow", "jobName", "since"]
    )

    static let analyticsWaits = ControlJSONSchema.object(
        ["macOS": poolWait, "linux": poolWait],
        required: ["macOS", "linux"]
    )

    static let analyticsSteps = ControlJSONSchema.object(
        [
            "jobs": .integer(minimum: 0),
            "filters": analyticsFilters,
            "steps": .array(.object(
                [
                    "name": .string(),
                    "number": .integer(minimum: 0),
                    "jobs": .integer(minimum: 0),
                    "duration": durationPair,
                    "shareOfJobTime": durationPair,
                    "slowest": .bool()
                ],
                required: ["name", "number", "jobs", "duration", "shareOfJobTime", "slowest"]
            )),
            "waits": analyticsWaits
        ],
        required: ["jobs", "filters", "steps", "waits"]
    )

    static let testFailure = ControlJSONSchema.object(
        [
            "name": .string(),
            "failures": .integer(minimum: 0),
            "jobs": .integer(minimum: 0)
        ],
        required: ["name", "failures", "jobs"]
    )

    static let analyticsTests = ControlJSONSchema.object(
        [
            "jobs": .integer(minimum: 0),
            "jobsWithTestData": .integer(minimum: 0),
            "jobsWithoutTestData": .integer(minimum: 0),
            "filters": analyticsFilters,
            "total": .integer(minimum: 0),
            "passed": .integer(minimum: 0),
            "failed": .integer(minimum: 0),
            "skipped": .integer(minimum: 0),
            "failures": .array(testFailure),
            "repeatedlyFailing": .array(testFailure),
            "slowest": .array(.object(
                [
                    "name": .string(),
                    "duration": durationPair,
                    "runs": .integer(minimum: 0)
                ],
                required: ["name", "duration", "runs"]
            )),
            "waits": analyticsWaits
        ],
        required: [
            "jobs", "jobsWithTestData", "jobsWithoutTestData", "filters", "total", "passed", "failed", "skipped",
            "failures", "repeatedlyFailing", "slowest", "waits"
        ]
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
