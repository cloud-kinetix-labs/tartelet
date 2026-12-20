import Foundation

extension ControlSchemas {
    static let autotuneActions = ["changed", "skipped", "kept", "rolledBack", "cancelled"]
    static let autotuneReasons = [
        "recommended",
        "holdoutRunning", "noRecommendation", "withheld", "otherHost", "unsupportedRoute", "belowConfidence", "noLimits",
        "atLimit", "cooldown", "rolledBackBefore", "staleAdvice", "noMatchingTemplate", "poolRunning", "capacity", "refused", "stateUnwritable",
        "limitsChanged", "historyUnavailable", "outsideLimits", "stateUnreadable",
        "noRegression", "insufficientEvidence", "changedSince",
        "queueWaitRegression", "failureRateRegression", "throughputDrop",
        "disabled"
    ]

    static let autotuneTarget = ControlJSONSchema.object(
        ["key": .string(), "from": .string(), "to": .string()], required: ["key", "from", "to"]
    )

    static let autotuneDecision = ControlJSONSchema.object(
        [
            "at": .string(description: "ISO 8601 time of the decision."),
            "action": .string(enum: autotuneActions),
            "reason": .string(enum: autotuneReasons),
            "detail": .string(),
            "type": ControlJSONSchema(oneOf: [.null(), .string(enum: diagnosisTypes)]),
            "confidence": nullableNumber,
            "targets": .array(autotuneTarget),
            "evidence": .array(.object(["metric": .string(), "value": .number()], required: ["metric", "value"]))
        ],
        required: ["at", "action", "reason", "detail", "type", "confidence", "targets", "evidence"]
    )

    static let autotuneRange = ControlJSONSchema(oneOf: [
        .null(),
        .object(["min": .integer(minimum: 0), "max": .integer(minimum: 0)], required: ["min", "max"])
    ])

    static let autotuneStatus = ControlJSONSchema.object(
        [
            "enabled": .bool(),
            "guardrails": .object(
                [
                    "macOSCount": autotuneRange,
                    "linuxCount": autotuneRange,
                    "vcpus": autotuneRange,
                    "memoryGiB": autotuneRange,
                    "templates": .array(.string()),
                    "cooldownSeconds": .integer(minimum: 0),
                    "holdoutSeconds": .integer(minimum: 0),
                    "regressionPercent": .integer(minimum: 1),
                    "minimumConfidence": .integer(minimum: 0)
                ],
                required: [
                    "macOSCount", "linuxCount", "vcpus", "memoryGiB", "templates", "cooldownSeconds", "holdoutSeconds",
                    "regressionPercent", "minimumConfidence"
                ]
            ),
            "tickSeconds": .integer(minimum: 1),
            "pending": ControlJSONSchema(oneOf: [
                .null(),
                .object(
                    ["targets": .array(autotuneTarget), "appliedAt": .string(), "holdoutEndsAt": .string()],
                    required: ["targets", "appliedAt", "holdoutEndsAt"]
                )
            ]),
            "lastDecision": ControlJSONSchema(oneOf: [.null(), autotuneDecision]),
            "nextEligibleAt": nullableString,
            "cooldowns": .array(.object(["key": .string(), "until": .string()], required: ["key", "until"])),
            "blocked": .array(.object(["key": .string(), "value": .string()], required: ["key", "value"])),
            "storageProblem": nullableString
        ],
        required: [
            "enabled", "guardrails", "tickSeconds", "pending", "lastDecision", "nextEligibleAt", "cooldowns", "blocked",
            "storageProblem"
        ]
    )

    static let autotuneEnable = ControlJSONSchema.object(
        ["enabled": .bool(), "changed": .bool()], required: ["enabled", "changed"]
    )

    static let autotuneDisable = ControlJSONSchema.object(
        ["enabled": .bool(), "changed": .bool(), "cancelledHoldout": .bool()], required: ["enabled", "changed", "cancelledHoldout"]
    )

    static let autotuneRun = ControlJSONSchema.object(
        ["dryRun": .bool(), "enabled": .bool(), "decisions": .array(autotuneDecision)],
        required: ["dryRun", "enabled", "decisions"]
    )
}
