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
                let outcome = applying(plan, recommendation: recommendation, guardrails: guardrails, state: state, dryRun: dryRun)
                decisions.append(outcome.decision)
                if let applied = outcome.state {
                    state = applied
                    return decisions
                }
                if outcome.decision.reason != "refused" {
                    return decisions
                }
            }
        }
        return decisions
    }

    /// Saves the holdout, re-reads what the write depends on, then writes. The new state is nil when nothing changed.
    private func applying(
        _ plan: Plan, recommendation: DiagnosisRecommendation, guardrails: AutotuneSettings, state: AutotuneState, dryRun: Bool
    ) -> (decision: AutotuneDecision, state: AutotuneState?) {
        func decision(_ action: AutotuneDecision.Action, _ reason: String, _ detail: String, _ targets: [AutotuneTarget]) -> AutotuneDecision {
            AutotuneDecision(
                at: now, action: action, reason: reason, detail: detail, type: recommendation.kind.rawValue,
                confidence: recommendation.confidence, targets: targets,
                evidence: recommendation.evidence.map { AuditEvidence(metric: $0.metric, value: $0.value) }
            )
        }
        let holdout = AutotuneDuration.holdout(guardrails)
        var applied = state
        applied.pending = AutotunePending(
            targets: plan.targets, pools: plan.pools, appliedAt: now, holdoutEndsAt: now.addingTimeInterval(holdout), limits: guardrails
        )
        for target in plan.targets {
            applied.lastChanged[target.key] = now
        }
        if dryRun {
            if let refusal = writeRefusal(plan.targets.flatMap { [$0.key, $0.to] }) {
                return (decision(.skipped, "refused", "\(refusal) \(Self.dryRunNote)", plan.targets), nil)
            }
        } else {
            guard !switchedOff else {
                return (offDuringPass(plan.targets, type: recommendation.kind.rawValue), nil)
            }
            // Nothing awaits between this check and the write, so what it reads is what the write meets.
            if let moved = plan.targets.first(where: { currentValue($0.key) != $0.from }) {
                return (decision(.skipped, "staleAdvice", "\(moved.key) changed to \(currentValue(moved.key) ?? "unset") during this run.", plan.targets), nil)
            }
            guard settings.autotune == guardrails else {
                return (decision(.skipped, "limitsChanged", "The autotune.* settings changed during this run; the next run uses them.", plan.targets), nil)
            }
            do {
                try store.save(applied)
            } catch {
                return (decision(.skipped, "stateUnwritable", "The controller's state could not be saved, so nothing was changed.", plan.targets), nil)
            }
            let written = settingsSet(plan.targets.flatMap { [$0.key, $0.to] })
            guard ControlJSON.isOK(written) else {
                try? store.save(state)
                return (decision(.skipped, "refused", ControlJSON.errorMessage(written), plan.targets), nil)
            }
        }
        let ends = Self.iso(now.addingTimeInterval(holdout))
        let outcome = dryRun
            ? " Would apply; a run would judge it after a holdout ending at \(ends). \(Self.dryRunNote)"
            : " Applied; judged after the holdout ends at \(ends)."
        return (decision(.changed, "recommended", recommendation.summary + outcome, plan.targets), applied)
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
        if let outside = Self.sizeOutside(size, guardrails) {
            return .skip("outsideLimits", "\(sizeText) is outside the limits: \(outside).", subject)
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
        let cooldown = AutotuneDuration.cooldown(guardrails)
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

    /// Nil when the counts fit, by the same check a start makes: CPU, memory, storage, macOS guests and memory pressure.
    private func capacityHold(counts: [RunnerPool: Int], templates: [RunnerPool: String]) async -> String? {
        do {
            let reading = try await readCapacity(templates)
            // The estimate already counts the guests running now; it checks only the VMs `counts` would add to them.
            switch CapacityEstimate(reading: reading, counts: counts, maximumCounts: maximumCounts).decision {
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

    func templateSpec(of template: String, for pool: RunnerPool) async -> GuestSpec? {
        guard !template.isEmpty, let spec = try? await readCapacity([pool: template]).templates[pool] else {
            return nil
        }
        return spec.os == (pool == .macOS ? .macOS : .linux) ? spec : nil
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
