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

    static let analyticsReport = ControlJSONSchema.object(
        [
            "accepted": .bool(),
            "stored": .bool(),
            "reason": nullableString,
            "kind": nullableString,
            "repository": nullableString,
            "jobID": nullableInteger
        ],
        required: ["accepted", "stored", "reason", "kind", "repository", "jobID"]
    )

    static let cacheFilters = ControlJSONSchema.object(
        ["repo": nullableString, "since": nullableString],
        required: ["repo", "since"]
    )

    static let analyticsCache = ControlJSONSchema.object(
        [
            "reports": .integer(minimum: 0),
            "hits": .integer(minimum: 0),
            "partials": .integer(minimum: 0),
            "misses": .integer(minimum: 0),
            "hitRate": nullableNumber,
            "restoreSeconds": durationPair,
            "restoreTotalSeconds": .number(),
            "saveSeconds": durationPair,
            "saveTotalSeconds": .number(),
            "sizeBytes": durationPair,
            "sizeTotalBytes": .integer(minimum: 0),
            "persistentReports": .integer(minimum: 0),
            "persistentHitRate": nullableNumber,
            "slowSetup": .array(.object(
                [
                    "repository": .string(),
                    "jobID": .integer(minimum: 0),
                    "setupSeconds": .number(),
                    "hitRate": .number()
                ],
                required: ["repository", "jobID", "setupSeconds", "hitRate"]
            )),
            "filters": cacheFilters
        ],
        required: [
            "reports", "hits", "partials", "misses", "hitRate", "restoreSeconds", "restoreTotalSeconds",
            "saveSeconds", "saveTotalSeconds", "sizeBytes", "sizeTotalBytes", "persistentReports",
            "persistentHitRate", "slowSetup", "filters"
        ]
    )

    static let analyticsSelective = ControlJSONSchema.object(
        [
            "skippedJobs": .array(.object(
                [
                    "repository": .string(),
                    "jobID": .integer(minimum: 0),
                    "step": nullableInteger,
                    "stepName": nullableString,
                    "estimatedSavedSeconds": nullableNumber
                ],
                required: ["repository", "jobID", "step", "stepName", "estimatedSavedSeconds"]
            )),
            "reducedRuns": .array(.object(
                [
                    "repository": .string(),
                    "jobID": .integer(minimum: 0),
                    "step": nullableInteger,
                    "stepName": nullableString,
                    "testsRun": .integer(minimum: 0),
                    "testsSkipped": .integer(minimum: 0),
                    "estimatedSavedSeconds": nullableNumber
                ],
                required: ["repository", "jobID", "step", "stepName", "testsRun", "testsSkipped", "estimatedSavedSeconds"]
            )),
            "testsRun": .integer(minimum: 0),
            "testsSkipped": .integer(minimum: 0),
            "estimatedSavedSeconds": nullableNumber,
            "unknownRepositories": .array(.string())
        ],
        required: [
            "skippedJobs", "reducedRuns", "testsRun", "testsSkipped", "estimatedSavedSeconds", "unknownRepositories"
        ]
    )

    /// JSON Schema of a hook report `analytics report` and the cache-share inbox accept.
    static let hookReport = ControlJSONSchema(
        type: .name("object"),
        description: "A cache report has kind cache, repository, jobID, key, result hit|partial|miss, sizeBytes, "
            + "restoreSeconds, saveSeconds and persistent. A selective-execution report has kind selective, repository, "
            + "jobID and outcome skipped|reduced; reduced also needs testsRun and testsSkipped. Optional: step, stepName, "
            + "template, estimatedSavedSeconds. Limits: jobID up to 2^53-1, step up to 10000, sizeBytes up to 100 TB, seconds "
            + "up to 10000000, testsRun and testsSkipped up to 1000000000. Secret-named fields and string values that look "
            + "like a token are refused. Unknown fields are dropped.",
        oneOf: [
            .object(
                [
                    "kind": .string(enum: ["cache"]),
                    "repository": .string(),
                    "jobID": .integer(minimum: 1),
                    "key": .string(),
                    "result": .string(enum: ["hit", "partial", "miss"]),
                    "sizeBytes": .integer(minimum: 0),
                    "restoreSeconds": .number(),
                    "saveSeconds": .number(),
                    "persistent": .bool(),
                    "step": .integer(minimum: 0),
                    "stepName": .string(),
                    "template": .string()
                ],
                required: [
                    "kind", "repository", "jobID", "key", "result", "sizeBytes", "restoreSeconds", "saveSeconds", "persistent"
                ],
                additional: .allowed(true)
            ),
            .object(
                [
                    "kind": .string(enum: ["selective"]),
                    "repository": .string(),
                    "jobID": .integer(minimum: 1),
                    "outcome": .string(enum: ["skipped", "reduced"]),
                    "testsRun": .integer(minimum: 0),
                    "testsSkipped": .integer(minimum: 0),
                    "estimatedSavedSeconds": .number(),
                    "step": .integer(minimum: 0),
                    "stepName": .string(),
                    "template": .string()
                ],
                required: ["kind", "repository", "jobID", "outcome"],
                additional: .allowed(true)
            )
        ]
    )
}
