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

    static let snapshotCoverage = ControlJSONSchema.object(
        [
            "from": ControlJSONSchema(type: .union(["string", "null"])),
            "to": ControlJSONSchema(type: .union(["string", "null"])),
            "jobCount": .integer(minimum: 0),
            "hostSampleCount": .integer(minimum: 0)
        ],
        required: ["from", "to", "jobCount", "hostSampleCount"]
    )

    static let snapshotJob = ControlJSONSchema.object(
        [
            "host": .string(),
            "repository": .string(),
            "jobID": .integer(minimum: 0),
            "workflow": nullableString,
            "jobName": nullableString,
            "runnerLabels": .array(.string()),
            "runnerName": nullableString,
            "pool": nullableString,
            "ranHere": .bool(),
            "createdAt": .string(),
            "startedAt": ControlJSONSchema(type: .union(["string", "null"])),
            "completedAt": ControlJSONSchema(type: .union(["string", "null"])),
            "queueWaitSeconds": nullableNumber,
            "durationSeconds": nullableNumber,
            "cpu": percentiles,
            "cpuPercents": .array(.number()),
            "peakMemoryBytes": nullableInteger,
            "diskReadBytes": nullableInteger,
            "diskWriteBytes": nullableInteger,
            "networkRxBytes": nullableInteger,
            "networkTxBytes": nullableInteger
        ],
        required: [
            "host", "repository", "jobID", "workflow", "jobName", "runnerLabels", "runnerName", "pool", "ranHere",
            "createdAt", "startedAt", "completedAt", "queueWaitSeconds", "durationSeconds", "cpu", "cpuPercents",
            "peakMemoryBytes", "diskReadBytes", "diskWriteBytes", "networkRxBytes", "networkTxBytes"
        ]
    )

    static let snapshotHour = ControlJSONSchema.object(
        [
            "host": .string(),
            "hourStart": .string(),
            "hour": .integer(minimum: 0),
            "utilization": nullableNumber,
            "idleSeconds": nullableNumber,
            "sampleCount": .integer(minimum: 0)
        ],
        required: ["host", "hourStart", "hour", "utilization", "idleSeconds", "sampleCount"]
    )

    static let analyticsSnapshot = ControlJSONSchema.object(
        [
            "schema": .integer(minimum: 1),
            "host": .string(),
            "hostID": .string(),
            "exportedAt": .string(),
            "coverage": snapshotCoverage,
            "jobs": .array(snapshotJob),
            "hostHours": .array(snapshotHour)
        ],
        required: ["schema", "host", "hostID", "exportedAt", "coverage", "jobs", "hostHours"]
    )

    static let fleetHost = ControlJSONSchema.object(
        [
            "name": .string(),
            "host": nullableString,
            "status": .string(),
            "lastSnapshotAt": ControlJSONSchema(type: .union(["string", "null"])),
            "coverage": snapshotCoverage
        ],
        required: ["name", "host", "status", "lastSnapshotAt"]
    )

    static let fleetTotals = ControlJSONSchema.object(
        [
            "jobCount": .integer(minimum: 0),
            "queueWait": percentiles,
            "duration": percentiles,
            "utilization": percentiles,
            "idleSeconds": nullableNumber,
            "cpu": percentiles,
            "peakMemoryBytes": nullableInteger
        ],
        required: ["jobCount", "queueWait", "duration", "utilization", "idleSeconds", "cpu", "peakMemoryBytes"]
    )

    static let fleetGroup = ControlJSONSchema.object(
        [
            "repo": .string(),
            "workflow": .string(),
            "jobName": .string(),
            "runnerLabel": .string(),
            "host": .string(),
            "hour": .integer(minimum: 0),
            "jobCount": .integer(minimum: 0),
            "demand": .integer(minimum: 0),
            "queueWait": percentiles,
            "duration": percentiles,
            "utilization": percentiles,
            "idleSeconds": nullableNumber
        ],
        required: ["jobCount", "demand", "queueWait", "duration", "utilization", "idleSeconds"]
    )

    static let analyticsFleet = ControlJSONSchema.object(
        [
            "partial": .bool(),
            "staleAfterSeconds": .number(),
            "groupBy": .array(.string()),
            "hosts": .array(fleetHost),
            "totals": fleetTotals,
            "groups": .array(fleetGroup),
            "storageProblem": nullableString
        ],
        required: ["partial", "staleAfterSeconds", "groupBy", "hosts", "totals", "groups", "storageProblem"]
    )
}
