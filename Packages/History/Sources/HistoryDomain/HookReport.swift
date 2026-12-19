import Foundation

/// Cache hit, partial restore, or miss, as a workflow or runner hook reports it.
public enum CacheHookResult: String, Codable, Sendable {
    case hit
    case partial
    case miss
}

/// Whether a selective-execution hook skipped a job or ran a reduced test set.
public enum SelectiveHookOutcome: String, Codable, Sendable {
    case skipped
    case reduced
}

/// One accepted cache report, linked to a job and optionally a step. Secrets and unknown fields are never stored.
public struct CacheHookRecord: Codable, Equatable, Sendable {
    public var recordedAt: Date
    public var repository: String
    public var jobID: Int
    public var step: Int?
    public var stepName: String?
    public var template: String?
    public var key: String
    public var result: CacheHookResult
    public var sizeBytes: Int
    public var restoreSeconds: Double
    public var saveSeconds: Double
    public var persistent: Bool

    public init(
        recordedAt: Date,
        repository: String,
        jobID: Int,
        step: Int? = nil,
        stepName: String? = nil,
        template: String? = nil,
        key: String,
        result: CacheHookResult,
        sizeBytes: Int,
        restoreSeconds: Double,
        saveSeconds: Double,
        persistent: Bool
    ) {
        self.recordedAt = recordedAt
        self.repository = repository
        self.jobID = jobID
        self.step = step
        self.stepName = stepName
        self.template = template
        self.key = key
        self.result = result
        self.sizeBytes = sizeBytes
        self.restoreSeconds = restoreSeconds
        self.saveSeconds = saveSeconds
        self.persistent = persistent
    }
}

/// One accepted selective-execution report, linked to a job and optionally a step.
public struct SelectiveHookRecord: Codable, Equatable, Sendable {
    public var recordedAt: Date
    public var repository: String
    public var jobID: Int
    public var step: Int?
    public var stepName: String?
    public var template: String?
    public var outcome: SelectiveHookOutcome
    public var testsRun: Int?
    public var testsSkipped: Int?
    public var estimatedSavedSeconds: Double?

    public init(
        recordedAt: Date,
        repository: String,
        jobID: Int,
        step: Int? = nil,
        stepName: String? = nil,
        template: String? = nil,
        outcome: SelectiveHookOutcome,
        testsRun: Int? = nil,
        testsSkipped: Int? = nil,
        estimatedSavedSeconds: Double? = nil
    ) {
        self.recordedAt = recordedAt
        self.repository = repository
        self.jobID = jobID
        self.step = step
        self.stepName = stepName
        self.template = template
        self.outcome = outcome
        self.testsRun = testsRun
        self.testsSkipped = testsSkipped
        self.estimatedSavedSeconds = estimatedSavedSeconds
    }
}

/// A parsed hook report, before it is stored.
public enum ParsedHookReport: Equatable, Sendable {
    case cache(CacheHookRecord)
    case selective(SelectiveHookRecord)
}

/// Why a hook report was refused. The job that produced it is never changed.
public enum HookReportProblem: Error, Equatable, Sendable {
    case malformed(String)
}

/// Reads a JSON hook report. Unknown fields are dropped. Secret-named fields are refused. Nothing is executed.
public enum HookReportParser {
    public static let maximumBytes = 64 * 1_024
    public static let maximumKeyLength = 512
    public static let maximumNameLength = 200
    public static let maximumSizeBytes = 1 << 40
    public static let maximumSeconds = 30 * 24 * 3_600.0
    public static let maximumTests = 10_000_000
    public static let maximumStep = 10_000

    static let secretKeys: Set<String> = [
        "token", "password", "secret", "authorization", "privatekey", "private_key",
        "credentials", "apikey", "api_key", "accesstoken", "access_token", "registrationtoken"
    ]

    public static func parse(_ data: Data, recordedAt: Date) -> Result<ParsedHookReport, HookReportProblem> {
        guard data.count <= maximumBytes else {
            return .failure(.malformed("The report is larger than \(maximumBytes) bytes."))
        }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return .failure(.malformed("The report is not a JSON object."))
        }
        if let secret = secretKey(in: object) {
            return .failure(.malformed("The report names a secret field (\(secret)) and was refused."))
        }
        guard let kind = string(object["kind"]) else {
            return .failure(.malformed("The report needs kind cache or selective."))
        }
        switch kind {
        case "cache":
            return parseCache(object, recordedAt: recordedAt).map(ParsedHookReport.cache)
        case "selective":
            return parseSelective(object, recordedAt: recordedAt).map(ParsedHookReport.selective)
        default:
            return .failure(.malformed("kind must be cache or selective."))
        }
    }

    public static func repository(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = trimmed.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty else {
            return nil
        }
        guard trimmed.count <= maximumNameLength, trimmed.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }) else {
            return nil
        }
        return trimmed
    }
}

private extension HookReportParser {
    static func parseCache(_ object: [String: Any], recordedAt: Date) -> Result<CacheHookRecord, HookReportProblem> {
        guard let identity = identity(object) else {
            return .failure(.malformed("A cache report needs repository as owner/name and a positive jobID."))
        }
        guard let key = clipped(string(object["key"]), limit: maximumKeyLength), !key.isEmpty else {
            return .failure(.malformed("A cache report needs a cache key."))
        }
        guard let resultRaw = string(object["result"]), let result = CacheHookResult(rawValue: resultRaw) else {
            return .failure(.malformed("A cache report needs result hit, partial or miss."))
        }
        guard let sizeBytes = integer(object["sizeBytes"]), sizeBytes >= 0, sizeBytes <= maximumSizeBytes else {
            return .failure(.malformed("A cache report needs sizeBytes as a whole number, 0 or more."))
        }
        guard let restoreSeconds = seconds(object["restoreSeconds"]) else {
            return .failure(.malformed("A cache report needs restoreSeconds as a number, 0 or more."))
        }
        guard let saveSeconds = seconds(object["saveSeconds"]) else {
            return .failure(.malformed("A cache report needs saveSeconds as a number, 0 or more."))
        }
        guard let persistent = boolean(object["persistent"]) else {
            return .failure(.malformed("A cache report needs persistent as true or false."))
        }
        return .success(CacheHookRecord(
            recordedAt: recordedAt,
            repository: identity.repository,
            jobID: identity.jobID,
            step: identity.step,
            stepName: identity.stepName,
            template: identity.template,
            key: key,
            result: result,
            sizeBytes: sizeBytes,
            restoreSeconds: restoreSeconds,
            saveSeconds: saveSeconds,
            persistent: persistent
        ))
    }

    static func parseSelective(_ object: [String: Any], recordedAt: Date) -> Result<SelectiveHookRecord, HookReportProblem> {
        guard let identity = identity(object) else {
            return .failure(.malformed("A selective-execution report needs repository as owner/name and a positive jobID."))
        }
        guard let outcomeRaw = string(object["outcome"]), let outcome = SelectiveHookOutcome(rawValue: outcomeRaw) else {
            return .failure(.malformed("A selective-execution report needs outcome skipped or reduced."))
        }
        var testsRun: Int?
        var testsSkipped: Int?
        if outcome == .reduced {
            guard let run = integer(object["testsRun"]), run >= 0, run <= maximumTests,
                  let skipped = integer(object["testsSkipped"]), skipped >= 0, skipped <= maximumTests else {
                return .failure(.malformed("A reduced test run needs testsRun and testsSkipped as whole numbers, 0 or more."))
            }
            testsRun = run
            testsSkipped = skipped
        }
        var saved: Double?
        if object["estimatedSavedSeconds"] != nil {
            guard let value = seconds(object["estimatedSavedSeconds"]) else {
                return .failure(.malformed("estimatedSavedSeconds must be a number, 0 or more."))
            }
            saved = value
        }
        return .success(SelectiveHookRecord(
            recordedAt: recordedAt,
            repository: identity.repository,
            jobID: identity.jobID,
            step: identity.step,
            stepName: identity.stepName,
            template: identity.template,
            outcome: outcome,
            testsRun: testsRun,
            testsSkipped: testsSkipped,
            estimatedSavedSeconds: saved
        ))
    }

    struct Identity {
        var repository: String
        var jobID: Int
        var step: Int?
        var stepName: String?
        var template: String?
    }

    static func identity(_ object: [String: Any]) -> Identity? {
        guard let repository = repository(string(object["repository"]) ?? ""),
              let jobID = integer(object["jobID"]), jobID > 0 else {
            return nil
        }
        var step: Int?
        if object["step"] != nil {
            guard let value = integer(object["step"]), value >= 0, value <= maximumStep else {
                return nil
            }
            step = value
        }
        let stepName = clipped(string(object["stepName"]), limit: maximumNameLength)
        let template = clipped(string(object["template"]), limit: maximumNameLength)
        return Identity(repository: repository, jobID: jobID, step: step, stepName: stepName, template: template)
    }

    static func secretKey(in object: [String: Any]) -> String? {
        for key in object.keys where secretKeys.contains(key.lowercased()) {
            return key
        }
        return nil
    }

    static func string(_ value: Any?) -> String? {
        value as? String
    }

    static func integer(_ value: Any?) -> Int? {
        guard let number = jsonNumber(value) else {
            return nil
        }
        if CFNumberIsFloatType(number) {
            let double = number.doubleValue
            guard double.isFinite, double.rounded() == double else {
                return nil
            }
            return Int(exactly: double)
        }
        var stored: Int64 = 0
        guard CFNumberGetValue(number, .sInt64Type, &stored) else {
            return nil
        }
        return Int(exactly: stored)
    }

    static func number(_ value: Any?) -> Double? {
        guard let value = jsonNumber(value)?.doubleValue, value.isFinite else {
            return nil
        }
        return value
    }

    static func seconds(_ value: Any?) -> Double? {
        guard let value = number(value), value >= 0, value <= maximumSeconds else {
            return nil
        }
        return value
    }

    static func boolean(_ value: Any?) -> Bool? {
        guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else {
            return nil
        }
        return number.boolValue
    }

    /// JSON numbers arrive as NSNumber. True and false are NSNumber too, and 0 and 1 can look like Bool, so only a real boolean is refused here.
    static func jsonNumber(_ value: Any?) -> NSNumber? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else {
            return nil
        }
        return number
    }

    static func clipped(_ value: String?, limit: Int) -> String? {
        guard let value else {
            return nil
        }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= limit,
              trimmed.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }) else {
            return nil
        }
        return trimmed
    }
}
