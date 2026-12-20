import ControlProtocol
import Foundation
import HistoryDomain
import SettingsDomain
import VirtualMachineDomain

extension AutotuneCommands {
    func status() -> Data {
        let guardrails = settings.autotune
        let loaded = store.load()
        let state = (try? loaded.get()) ?? AutotuneState()
        let cooldown = TelemetryDuration.parse(guardrails.cooldown) ?? 0
        let cooldowns = state.lastChanged
            .map { (key: $0.key, until: $0.value.addingTimeInterval(cooldown)) }
            .filter { $0.until > now }
            .sorted { $0.key < $1.key }
        let cooling = Dictionary(uniqueKeysWithValues: cooldowns.map { ($0.key, $0.until) })
        let guarded = Self.guardedKeys(guardrails)
        let allCooling = !guarded.isEmpty && guarded.allSatisfy { cooling[$0] != nil }
        let next = state.pending.map { max($0.holdoutEndsAt, now) } ?? (allCooling ? guarded.compactMap { cooling[$0] }.min() : nil)
        return reply(AutotuneStatusProjection(
            enabled: guardrails.enabled,
            guardrails: .init(
                macOSCount: JSONMetric(value: guardrails.macOSCount.map(AutotuneStatusProjection.Range.init)),
                linuxCount: JSONMetric(value: guardrails.linuxCount.map(AutotuneStatusProjection.Range.init)),
                vcpus: JSONMetric(value: guardrails.vcpus.map(AutotuneStatusProjection.Range.init)),
                memoryGiB: JSONMetric(value: guardrails.memoryGiB.map(AutotuneStatusProjection.Range.init)),
                templates: guardrails.templates,
                cooldownSeconds: Int(cooldown),
                holdoutSeconds: Int(TelemetryDuration.parse(guardrails.holdout) ?? 0),
                regressionPercent: guardrails.regressionPercent,
                minimumConfidence: guardrails.minimumConfidence
            ),
            tickSeconds: ControlCommands.autotuneTickSeconds,
            pending: JSONMetric(value: state.pending.map { pending in
                AutotuneStatusProjection.Pending(targets: pending.targets, appliedAt: pending.appliedAt, holdoutEndsAt: pending.holdoutEndsAt)
            }),
            lastDecision: JSONMetric(value: state.lastDecision),
            nextEligibleAt: JSONMetric(value: next),
            cooldowns: cooldowns.map { AutotuneStatusProjection.Cooldown(key: $0.key, until: $0.until) },
            blocked: state.blocked.keys.sorted().flatMap { key in
                (state.blocked[key] ?? []).map { AutotuneStatusProjection.Blocked(key: key, value: $0) }
            },
            storageProblem: JSONMetric(value: { if case let .failure(problem) = loaded { problem.message } else { nil } }())
        ))
    }

    /// Settings keys the controller may change: those with limits, and the templates when a size limit and a template list are set.
    static func guardedKeys(_ guardrails: AutotuneSettings) -> [String] {
        var keys: [String] = []
        if guardrails.macOSCount != nil {
            keys.append("macOS.count")
        }
        if guardrails.linuxCount != nil {
            keys.append("linux.count")
        }
        if guardrails.vcpus != nil || guardrails.memoryGiB != nil, !guardrails.templates.isEmpty {
            keys += ["macOS.template", "linux.template"]
        }
        return keys
    }
}

struct AutotuneStatusProjection: Encodable {
    struct Range: Encodable {
        var min: Int
        var max: Int

        init(_ range: ClosedRange<Int>) {
            min = range.lowerBound
            max = range.upperBound
        }
    }

    struct Guardrails: Encodable {
        var macOSCount: JSONMetric<Range>
        var linuxCount: JSONMetric<Range>
        var vcpus: JSONMetric<Range>
        var memoryGiB: JSONMetric<Range>
        var templates: [String]
        var cooldownSeconds: Int
        var holdoutSeconds: Int
        var regressionPercent: Int
        var minimumConfidence: Int
    }

    struct Pending: Encodable {
        var targets: [AutotuneTarget]
        var appliedAt: Date
        var holdoutEndsAt: Date
    }

    struct Cooldown: Encodable {
        var key: String
        var until: Date
    }

    struct Blocked: Encodable {
        var key: String
        var value: String
    }

    var enabled: Bool
    var guardrails: Guardrails
    var tickSeconds: Int
    var pending: JSONMetric<Pending>
    var lastDecision: JSONMetric<AutotuneDecision>
    var nextEligibleAt: JSONMetric<Date>
    var cooldowns: [Cooldown]
    var blocked: [Blocked]
    var storageProblem: JSONMetric<String>
}
