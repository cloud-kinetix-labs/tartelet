import ControlProtocol
import Foundation
import HistoryDomain
import SettingsDomain
import VirtualMachineDomain

/// Turning diagnose's advice into at most one change, through every guardrail.
extension AutotuneCommands {
    struct Plan {
        var targets: [AutotuneTarget]
        var pools: [String]
    }

    enum Evaluation {
        case skip(String, String, [AutotuneTarget])
        case apply(Plan)
    }

    static var tunedKinds: [DiagnosisKind] {
        [.vmRightSize, .poolRebalance]
    }

    func advise(guardrails: AutotuneSettings, state: inout AutotuneState, dryRun: Bool) async -> [AutotuneDecision] {
        let diagnosis = await diagnose(now)
        let candidates = diagnosis.recommendations.filter { Self.tunedKinds.contains($0.kind) }
        guard !candidates.isEmpty else {
            let rows = diagnosis.coverage.filter { Self.tunedKinds.contains($0.kind) }
            let withheld = rows.contains { if case .withheld = $0.status { true } else { false } }
            return [AutotuneDecision(
                at: now, action: .skipped, reason: withheld ? "withheld" : "noRecommendation",
                detail: rows.map { "\($0.kind.rawValue): \(Self.text($0.status)). \($0.detail)" }.joined(separator: " ")
            )]
        }
        var decisions: [AutotuneDecision] = []
        for recommendation in candidates {
            let evidence = recommendation.evidence.map { AuditEvidence(metric: $0.metric, value: $0.value) }
            func decision(_ action: AutotuneDecision.Action, _ reason: String, _ detail: String, _ targets: [AutotuneTarget]) -> AutotuneDecision {
                AutotuneDecision(
                    at: now, action: action, reason: reason, detail: detail, type: recommendation.kind.rawValue,
                    confidence: recommendation.confidence, targets: targets, evidence: evidence
                )
            }
            switch await evaluate(recommendation, guardrails: guardrails, state: state) {
            case let .skip(reason, detail, targets):
                decisions.append(decision(.skipped, reason, detail, targets))
            case let .apply(plan):
                let holdout = TelemetryDuration.parse(guardrails.holdout) ?? 86_400
                var applied = state
                applied.pending = AutotunePending(
                    targets: plan.targets, pools: plan.pools, appliedAt: now, holdoutEndsAt: now.addingTimeInterval(holdout)
                )
                for target in plan.targets {
                    applied.lastChanged[target.key] = now
                }
                if !dryRun {
                    guard !switchedOff else {
                        decisions.append(offDuringPass(plan.targets, type: recommendation.kind.rawValue))
                        return decisions
                    }
                    // The holdout is saved before the write, so a change is never made without one.
                    do {
                        try store.save(applied)
                    } catch {
                        decisions.append(decision(
                            .skipped, "stateUnwritable", "The controller's state could not be saved, so nothing was changed.", plan.targets
                        ))
                        return decisions
                    }
                    let written = settingsSet(plan.targets.flatMap { [$0.key, $0.to] })
                    guard ControlJSON.isOK(written) else {
                        try? store.save(state)
                        decisions.append(decision(.skipped, "refused", ControlJSON.errorMessage(written), plan.targets))
                        continue
                    }
                }
                state = applied
                decisions.append(decision(
                    .changed, "recommended",
                    recommendation.summary + " Applied; judged after the holdout ends at \(Self.iso(now.addingTimeInterval(holdout))).",
                    plan.targets
                ))
                return decisions
            }
        }
        return decisions
    }

    private func evaluate(_ recommendation: DiagnosisRecommendation, guardrails: AutotuneSettings, state: AutotuneState) async -> Evaluation {
        guard recommendation.apply.host == FleetLedger.thisMac else {
            return .skip("otherHost", "The advice is for \(recommendation.apply.host ?? "another Mac"); this controller changes only this Mac.", [])
        }
        guard recommendation.confidence * 100 >= Double(guardrails.minimumConfidence) else {
            return .skip(
                "belowConfidence",
                "Confidence \(Int((recommendation.confidence * 100).rounded()))% is below autotune.minimumConfidence \(guardrails.minimumConfidence)%.",
                []
            )
        }
        guard let pool = recommendation.target.pool.flatMap(RunnerPool.init(rawValue:)) else {
            return .skip("unsupportedRoute", "The advice names no runner pool.", [])
        }
        switch (recommendation.kind, recommendation.apply.route) {
        case (.poolRebalance, .settingsSet):
            return await poolCount(recommendation, pool: pool, guardrails: guardrails, state: state)
        case (.poolRebalance, .allocationApply):
            return await poolMix(guardrails: guardrails, state: state)
        case (.vmRightSize, .settingsSet):
            return await vmSize(recommendation, pool: pool, guardrails: guardrails, state: state)
        default:
            return .skip("unsupportedRoute", "Only pool counts and VM sizes are tuned.", [])
        }
    }

    private func poolCount(
        _ recommendation: DiagnosisRecommendation, pool: RunnerPool, guardrails: AutotuneSettings, state: AutotuneState
    ) async -> Evaluation {
        let key = "\(pool.rawValue).count"
        let current = settings[pool: pool, \.numberOfVirtualMachines]
        guard let change = recommendation.changes.first(where: { $0.name == key }),
              case let .number(from)? = change.from, case let .number(to) = change.to else {
            return .skip("unsupportedRoute", "The advice carries no \(key) change.", [])
        }
        let advised = Int(to)
        guard let limits = countLimits(pool, guardrails) else {
            return .skip("noLimits", "autotune.\(key) is not set, so \(key) is never changed.", [target(key, current, advised)])
        }
        guard Int(from) == current else {
            return .skip("staleAdvice", "The advice starts from \(key) \(Int(from)), but it is \(current) now.", [target(key, current, advised)])
        }
        let next = min(max(advised, limits.lowerBound), limits.upperBound)
        guard Self.towards(advised, from: current, next) else {
            return .skip(
                "atLimit", "The advice moves \(key) from \(current) to \(advised); autotune.\(key) \(Self.text(limits)) allows no step that way.",
                [target(key, current, advised)]
            )
        }
        let targets = [target(key, current, next)]
        if let refusal = gate(targets, guardrails: guardrails, state: state) {
            return refusal
        }
        var counts = currentCounts
        counts[pool] = next
        if next > current, let hold = await capacityHold(counts: counts, templates: currentTemplates) {
            return .skip("capacity", "The host capacity check holds \(key) \(next): \(hold)", targets)
        }
        return .apply(Plan(targets: targets, pools: [pool.rawValue]))
    }

    /// A same-host mix: `allocation apply`'s review picks both counts, and each must sit inside its limits as given.
    private func poolMix(guardrails: AutotuneSettings, state: AutotuneState) async -> Evaluation {
        let reply = await reviewAllocation()
        let object = (try? JSONSerialization.jsonObject(with: reply) as? [String: Any]) ?? [:]
        let result = object["result"] as? [String: Any] ?? [:]
        guard ControlJSON.isOK(reply), let proposed = result["proposed"] as? [String: Any] else {
            let reasons = (result["reasons"] as? [String] ?? []).joined(separator: ", ")
            return .skip(
                "noRecommendation",
                ControlJSON.isOK(reply) ? "The allocation review proposes no change\(reasons.isEmpty ? "" : ": \(reasons)")." : ControlJSON.errorMessage(reply),
                []
            )
        }
        var counts = currentCounts
        var targets: [AutotuneTarget] = []
        for pool in RunnerPool.allCases {
            let key = "\(pool.rawValue).count"
            let current = counts[pool] ?? 0
            guard let next = proposed[pool.rawValue] as? Int, next != current else {
                continue
            }
            guard let limits = countLimits(pool, guardrails) else {
                return .skip("noLimits", "autotune.\(key) is not set, so \(key) is never changed.", [target(key, current, next)])
            }
            guard limits.contains(next) else {
                return .skip(
                    "atLimit", "The allocation review proposes \(key) \(next), outside autotune.\(key) \(Self.text(limits)).",
                    [target(key, current, next)]
                )
            }
            targets.append(target(key, current, next))
            counts[pool] = next
        }
        guard !targets.isEmpty else {
            return .skip("noRecommendation", "The allocation review proposes the current counts.", [])
        }
        if let refusal = gate(targets, guardrails: guardrails, state: state) {
            return refusal
        }
        if let hold = await capacityHold(counts: counts, templates: currentTemplates) {
            return .skip("capacity", "The host capacity check holds the reviewed counts: \(hold)", targets)
        }
        return .apply(Plan(targets: targets, pools: targets.map { String($0.key.split(separator: ".")[0]) }))
    }

    /// VM size comes from the template, so a size change switches the pool to a listed template of exactly that size.
    private func vmSize(
        _ recommendation: DiagnosisRecommendation, pool: RunnerPool, guardrails: AutotuneSettings, state: AutotuneState
    ) async -> Evaluation {
        let key = "\(pool.rawValue).template"
        let templateName = settings[pool: pool, \.virtualMachine].templateName ?? ""
        let vcpus = recommendation.changes.first { $0.name == "vcpus" }
        let memory = recommendation.changes.first { $0.name == "memoryBytes" }
        let subject = [AutotuneTarget(key: key, from: templateName, to: "")]
        if vcpus != nil, guardrails.vcpus == nil {
            return .skip("noLimits", "autotune.vcpus is not set, so VM vCPUs are never changed.", subject)
        }
        if memory != nil, guardrails.memoryGiB == nil {
            return .skip("noLimits", "autotune.memoryGiB is not set, so VM memory is never changed.", subject)
        }
        guard let spec = await templateSpec(of: templateName, for: pool),
              Self.number(vcpus?.from) ?? Double(spec.cpuCount) == Double(spec.cpuCount),
              Self.number(memory?.from) ?? Double(spec.memoryBytes) == Double(spec.memoryBytes) else {
            return .skip("staleAdvice", "The advice's VM size is not the size of \(key) \(templateName) now.", subject)
        }
        let cpu = Self.step(Self.number(vcpus?.to).map(Int.init), from: spec.cpuCount, within: guardrails.vcpus)
        let currentGiB = Int(spec.memoryBytes >> 30)
        let gib = Self.step(Self.number(memory?.to).map { Int(UInt64($0) >> 30) }, from: currentGiB, within: guardrails.memoryGiB)
        let size = GuestSpec(os: spec.os, cpuCount: cpu, memoryBytes: gib == currentGiB ? spec.memoryBytes : UInt64(gib) << 30)
        let sizeText = "\(cpu) vCPUs and \(RunnerSize.gib(size.memoryBytes))"
        guard size != spec else {
            return .skip("atLimit", "autotune.vcpus and autotune.memoryGiB allow no step towards the advised size.", subject)
        }
        guard !pools.fleet(pool).isStarted else {
            return .skip("poolRunning", "\(key) cannot change while the \(pool.rawValue) pool is running; it would switch to \(sizeText).", subject)
        }
        guard let match = await template(sized: size, for: pool, from: guardrails.templates, excluding: templateName) else {
            return .skip("noMatchingTemplate", "No template in autotune.templates has \(sizeText).", subject)
        }
        let targets = [AutotuneTarget(key: key, from: templateName, to: match)]
        if let refusal = gate(targets, guardrails: guardrails, state: state) {
            return refusal
        }
        var templates = currentTemplates
        templates[pool] = match
        if let hold = await capacityHold(counts: currentCounts, templates: templates) {
            return .skip("capacity", "The host capacity check holds \(match): \(hold)", targets)
        }
        return .apply(Plan(targets: targets, pools: [pool.rawValue]))
    }

    /// The first listed template, by name, whose vCPUs and memory are exactly `size`.
    private func template(sized size: GuestSpec, for pool: RunnerPool, from names: [String], excluding current: String) async -> String? {
        for name in names.sorted() where name != current {
            if await templateSpec(of: name, for: pool) == size {
                return name
            }
        }
        return nil
    }

    /// Cooldown and rollback blocks, which apply to every target of a change.
    private func gate(_ targets: [AutotuneTarget], guardrails: AutotuneSettings, state: AutotuneState) -> Evaluation? {
        let cooldown = TelemetryDuration.parse(guardrails.cooldown) ?? 86_400
        for target in targets {
            if let last = state.lastChanged[target.key], now < last.addingTimeInterval(cooldown) {
                return .skip(
                    "cooldown",
                    "\(target.key) was changed at \(Self.iso(last)); autotune.cooldown \(guardrails.cooldown) keeps it until "
                        + "\(Self.iso(last.addingTimeInterval(cooldown))).",
                    targets
                )
            }
            if state.blocked[target.key]?.contains(target.to) == true {
                return .skip(
                    "rolledBackBefore",
                    "\(target.key) \(target.to) was rolled back before; `analytics autotune enable` allows it again.",
                    targets
                )
            }
        }
        return nil
    }

    /// Nil when the counts fit. A running pool needs room only for the VMs it adds; a stopped one for all of them.
    private func capacityHold(counts: [RunnerPool: Int], templates: [RunnerPool: String]) async -> String? {
        do {
            let reading = try await readCapacity(templates)
            var starting: [RunnerPool: Int] = [:]
            for pool in RunnerPool.allCases {
                let count = counts[pool] ?? 0
                starting[pool] = pools.fleet(pool).isStarted ? max(0, count - (currentCounts[pool] ?? 0)) : count
            }
            switch CapacityEstimate(reading: reading, counts: starting, maximumCounts: maximumCounts).decision {
            case .admit:
                return nil
            case let .hold(reasons):
                return reasons.map(\.description).joined(separator: "; ")
            case nil:
                return "a pool with VMs has no readable template"
            }
        } catch {
            return error.localizedDescription
        }
    }

    private func templateSpec(of template: String, for pool: RunnerPool) async -> GuestSpec? {
        guard !template.isEmpty, let spec = try? await readCapacity([pool: template]).templates[pool] else {
            return nil
        }
        return spec.os == (pool == .macOS ? .macOS : .linux) ? spec : nil
    }

    private func countLimits(_ pool: RunnerPool, _ guardrails: AutotuneSettings) -> ClosedRange<Int>? {
        let limits = pool == .macOS ? guardrails.macOSCount : guardrails.linuxCount
        return limits.map { $0.lowerBound ... min($0.upperBound, maximumCounts[pool] ?? $0.upperBound) }
    }

    private func target(_ key: String, _ from: Int, _ to: Int) -> AutotuneTarget {
        AutotuneTarget(key: key, from: String(from), to: String(to))
    }

    var currentCounts: [RunnerPool: Int] {
        Dictionary(uniqueKeysWithValues: RunnerPool.allCases.map { ($0, settings[pool: $0, \.numberOfVirtualMachines]) })
    }

    var currentTemplates: [RunnerPool: String] {
        RunnerPool.allCases.reduce(into: [:]) { templates, pool in
            templates[pool] = settings[pool: pool, \.virtualMachine].templateName
        }
    }

    func currentValue(_ key: String) -> String? {
        for pool in RunnerPool.allCases {
            if key == "\(pool.rawValue).count" {
                return String(settings[pool: pool, \.numberOfVirtualMachines])
            }
            if key == "\(pool.rawValue).template" {
                return settings[pool: pool, \.virtualMachine].templateName ?? ""
            }
        }
        return nil
    }

    /// The advised value clamped to `limits`, or `current` when there is no advice or the clamp would not move towards it.
    static func step(_ advised: Int?, from current: Int, within limits: ClosedRange<Int>?) -> Int {
        guard let advised, let limits else {
            return current
        }
        let next = min(max(advised, limits.lowerBound), limits.upperBound)
        return towards(advised, from: current, next) ? next : current
    }

    /// True when `next` differs from `current` and moves the same way as the advice.
    static func towards(_ advised: Int, from current: Int, _ next: Int) -> Bool {
        next != current && (next - current).signum() == (advised - current).signum()
    }

    static func number(_ value: DiagnosisValue?) -> Double? {
        if case let .number(number)? = value {
            return number
        }
        return nil
    }

    static func text(_ range: ClosedRange<Int>) -> String {
        "\(range.lowerBound)-\(range.upperBound)"
    }

    static func text(_ status: DiagnosisStatus) -> String {
        switch status {
        case .recommended:
            "recommended"
        case .noFinding:
            "no finding"
        case let .withheld(reason):
            "withheld (\(reason.rawValue))"
        }
    }
}

enum RunnerSize {
    static func gib(_ bytes: UInt64) -> String {
        let value = Double(bytes) / Double(1 << 30)
        return value.rounded() == value ? "\(Int(value)) GiB" : String(format: "%.1f GiB", value)
    }
}
