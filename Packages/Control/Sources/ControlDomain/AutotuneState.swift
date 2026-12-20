import ControlProtocol
import Foundation
import HistoryDomain
import SettingsDomain

/// `autotune.cooldown` and `autotune.holdout` in seconds, inside their bounds whatever the stored text says.
enum AutotuneDuration {
    static func seconds(_ raw: String, fallback: String) -> Int {
        let bounds = ControlCommands.autotuneDurationBounds
        let parsed = TelemetryDuration.parse(raw) ?? TelemetryDuration.parse(fallback) ?? Double(bounds.upperBound)
        return Int(min(max(parsed, Double(bounds.lowerBound)), Double(bounds.upperBound)))
    }

    static func cooldown(_ guardrails: AutotuneSettings) -> TimeInterval {
        TimeInterval(seconds(guardrails.cooldown, fallback: AutotuneSettings.defaultCooldown))
    }

    static func holdout(_ guardrails: AutotuneSettings) -> TimeInterval {
        TimeInterval(seconds(guardrails.holdout, fallback: AutotuneSettings.defaultHoldout))
    }
}

struct AutotuneTarget: Codable, Equatable, Sendable {
    var key: String
    var from: String
    var to: String
}

struct AutotuneDecision: Codable, Equatable, Sendable {
    enum Action: String, Codable, Sendable {
        case changed, skipped, kept, rolledBack, cancelled
    }

    var at: Date
    var action: Action
    var reason: String
    var detail: String
    var type: String?
    var confidence: Double?
    var targets: [AutotuneTarget] = []
    var evidence: [AuditEvidence] = []

    /// What a skip is remembered under, so the same skip is audited once.
    var subject: String {
        targets.first?.key ?? type ?? "pass"
    }

    enum CodingKeys: String, CodingKey {
        case at, action, reason, detail, type, confidence, targets, evidence
    }

    /// Optional keys are written as null, so every decision has the same keys.
    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(at, forKey: .at)
        try container.encode(action, forKey: .action)
        try container.encode(reason, forKey: .reason)
        try container.encode(detail, forKey: .detail)
        try container.encode(type, forKey: .type)
        try container.encode(confidence, forKey: .confidence)
        try container.encode(targets, forKey: .targets)
        try container.encode(evidence, forKey: .evidence)
    }
}

/// A change whose holdout is running, with the values a rollback restores.
struct AutotunePending: Codable, Equatable, Sendable {
    var targets: [AutotuneTarget]
    var pools: [String]
    var appliedAt: Date
    var holdoutEndsAt: Date
    /// The `autotune.*` settings the change was made under, so a rollback can tell limits tightened since from a value
    /// that was already outside them. Nil in a state file from before it was kept.
    var limits: AutotuneSettings?
}

struct AutotuneState: Codable, Equatable, Sendable {
    var pending: AutotunePending?
    var lastDecision: AutotuneDecision?
    /// When each settings key was last changed or rolled back by the controller.
    var lastChanged: [String: Date] = [:]
    /// Values a rollback rejected, by key. Cleared by `analytics autotune enable`.
    var blocked: [String: [String]] = [:]
    /// The reason of the last skip audited for each subject.
    var lastSkips: [String: String] = [:]
}

/// The controller's state, in a file so a restart still knows which change is in its holdout. Without a directory it is
/// kept in memory.
@MainActor
final class AutotuneStore {
    static let fileName = "autotune.json"

    private let fileURL: URL?
    private var memory = AutotuneState()
    /// Set while a run that may write decides, so two such runs never act on the same state. A dry run never sets it.
    var isRunning = false
    /// The last unreadable-state problem a timed pass audited, so a stuck file is recorded once.
    var auditedProblem: String?

    init(directory: URL?) {
        fileURL = directory?.appending(path: Self.fileName)
    }

    func load() -> Result<AutotuneState, AutotuneStoreProblem> {
        guard let fileURL else {
            return .success(memory)
        }
        guard FileManager.default.fileExists(atPath: fileURL.path(percentEncoded: false)) else {
            return .success(AutotuneState())
        }
        do {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            return .success(try decoder.decode(AutotuneState.self, from: Data(contentsOf: fileURL)))
        } catch {
            return .failure(AutotuneStoreProblem(message: "The auto-tuning state at \(fileURL.path(percentEncoded: false)) could not be read."))
        }
    }

    func save(_ state: AutotuneState) throws {
        guard let fileURL else {
            memory = state
            return
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
        )
        try encoder.encode(state).write(to: fileURL, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path(percentEncoded: false))
    }
}

struct AutotuneStoreProblem: Error, Equatable {
    var message: String
}
