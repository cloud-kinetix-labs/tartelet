import Foundation

extension ControlSchemas {
    static let diagnosisTypes = [
        "vmRightSize", "poolRebalance", "timeOfDayShift", "redundantCI", "selectiveTests", "cacheKey", "preinstalledTemplate"
    ]
    static let diagnosisReasons = [
        "noFleetData", "fleetStoreUnreadable", "jobHistoryUnreadable", "hookStoreUnreadable", "staleFleetData", "noVMSpec", "noPoolCounts",
        "tooFewJobs", "tooFewDays", "noJobHistory", "noTestData", "noHookData", "tooFewReports", "localDataOnly"
    ]

    static let diagnosisEstimate = ControlJSONSchema(oneOf: [
        .null(),
        .object(
            ["metric": .string(), "current": .number(), "estimated": .number(), "change": .number()],
            required: ["metric", "current", "estimated", "change"]
        )
    ])

    static let diagnosisValue = ControlJSONSchema(type: .union(["number", "string", "null"]))

    static let diagnosisRecommendation = ControlJSONSchema.object(
        [
            "rank": .integer(minimum: 1),
            "type": .string(enum: diagnosisTypes),
            "target": .object(
                [
                    "host": nullableString,
                    "pool": nullableString,
                    "repository": nullableString,
                    "workflow": nullableString,
                    "jobName": nullableString,
                    "cacheKey": nullableString,
                    "hours": .array(.integer(minimum: 0))
                ],
                required: ["host", "pool", "repository", "workflow", "jobName", "cacheKey", "hours"]
            ),
            "summary": .string(),
            "evidence": .array(.object(["metric": .string(), "value": .number()], required: ["metric", "value"])),
            "confidence": .number(),
            "estimatedQueueWaitChange": diagnosisEstimate,
            "estimatedUtilizationChange": diagnosisEstimate,
            "estimatedSavedSeconds": nullableNumber,
            "changes": .array(.object(
                ["name": .string(), "from": diagnosisValue, "to": ControlJSONSchema(type: .union(["number", "string"]))],
                required: ["name", "from", "to"]
            )),
            "apply": .object(
                [
                    "route": .string(enum: ["settings set", "allocation apply", "workflow PR"]),
                    "host": nullableString,
                    "keys": .array(.string()),
                    "command": nullableString
                ],
                required: ["route", "host", "keys", "command"]
            )
        ],
        required: [
            "rank", "type", "target", "summary", "evidence", "confidence", "estimatedQueueWaitChange",
            "estimatedUtilizationChange", "estimatedSavedSeconds", "changes", "apply"
        ]
    )

    static let analyticsDiagnose = ControlJSONSchema.object(
        [
            "since": .string(),
            "host": nullableString,
            "window": .object(["from": nullableString, "to": nullableString], required: ["from", "to"]),
            "hosts": .array(.object(
                ["name": .string(), "status": .string(), "used": .bool()],
                required: ["name", "status", "used"]
            )),
            "recommendations": .array(diagnosisRecommendation),
            "coverage": .array(.object(
                [
                    "type": .string(enum: diagnosisTypes),
                    "status": .string(enum: ["recommended", "noFinding", "withheld"]),
                    "reason": ControlJSONSchema(oneOf: [.null(), .string(enum: diagnosisReasons)]),
                    "detail": .string()
                ],
                required: ["type", "status", "reason", "detail"]
            )),
            "storageProblem": nullableString
        ],
        required: ["since", "host", "window", "hosts", "recommendations", "coverage", "storageProblem"]
    )
}
