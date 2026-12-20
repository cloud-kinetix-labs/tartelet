import ControlProtocol
import Foundation
import HistoryDomain
import SettingsDomain
import VirtualMachineDomain

/// Judging a change once its holdout ends: keep it, or roll it back to the values it replaced.
extension AutotuneCommands {
    func judge(
        _ pending: AutotunePending, guardrails: AutotuneSettings, state: inout AutotuneState, dryRun: Bool
    ) async -> [AutotuneDecision] {
        guard now >= pending.holdoutEndsAt else {
            return [AutotuneDecision(
                at: now, action: .skipped, reason: "holdoutRunning",
                detail: "A change is in its holdout until \(Self.iso(pending.holdoutEndsAt)); nothing else changes before it is judged.",
                targets: pending.targets
            )]
        }
        // Jobs reach the ledger only through an import, so read GitHub first. A dry run reads what is stored.
        let importProblem = dryRun ? nil : await importHistory()
        let saved = await savedJobs()
        if let problem = importProblem ?? saved.problem {
            return [AutotuneDecision(
                at: now, action: .skipped, reason: "historyUnavailable",
                detail: "Job history could not be read (\(problem)), so the change stays in its holdout and is judged on a later run.",
                targets: pending.targets
            )]
        }
        let comparison = HoldoutComparison(pending, jobs: saved.jobs, runnerPrefixes: templateRunnerPrefixes(pending))
        var evidence = comparison.evidence
        evidence.append(AuditEvidence(metric: "regressionPercent", value: Double(guardrails.regressionPercent)))
        guard let regression = comparison.regression(percent: guardrails.regressionPercent) else {
            state.pending = nil
            return [AutotuneDecision(
                at: now, action: .kept, reason: comparison.isThin ? "insufficientEvidence" : "noRegression",
                detail: comparison.keptDetail(percent: guardrails.regressionPercent), targets: pending.targets, evidence: evidence
            )]
        }
        return await rollBack(pending, regression: regression, evidence: evidence, state: &state, dryRun: dryRun)
    }

    /// A regression's rollback, unless the value moved since or the current limits no longer allow the old one.
    private func rollBack(
        _ pending: AutotunePending, regression: HoldoutComparison.Regression, evidence: [AuditEvidence], state: inout AutotuneState,
        dryRun: Bool
    ) async -> [AutotuneDecision] {
        func decision(_ action: AutotuneDecision.Action, _ reason: String, _ why: String) -> AutotuneDecision {
            AutotuneDecision(
                at: now, action: action, reason: reason, detail: "\(regression.detail) \(why)", targets: pending.targets, evidence: evidence
            )
        }
        func kept(_ reason: String, _ why: String) -> [AutotuneDecision] {
            state.pending = nil
            return [decision(.kept, reason, why)]
        }
        if let moved = pending.targets.first(where: { currentValue($0.key) != $0.to }) {
            return kept(
                "changedSince",
                "But \(moved.key) is now \(currentValue(moved.key) ?? "unset"), not the \(moved.to) applied, so someone changed it since and it is left alone."
            )
        }
        let limits = settings.autotune
        if let forbidden = await rollbackForbidden(pending, now: limits) {
            return kept("outsideLimits", "But \(forbidden), so the current value stays.")
        }
        var rolledBack = state
        rolledBack.pending = nil
        for target in pending.targets {
            rolledBack.lastChanged[target.key] = now
            rolledBack.blocked[target.key, default: []].append(target.to)
        }
        if dryRun {
            if let refusal = writeRefusal(pending.targets.flatMap { [$0.key, $0.from] }) {
                return [decision(.skipped, "refused", "A run's rollback would be refused: \(refusal) \(Self.dryRunNote)")]
            }
        } else if let refusal = writeRollback(pending, limits: limits, saving: rolledBack, restoring: state, skipped: { decision(.skipped, $0, $1) }) {
            return [refusal]
        }
        state = rolledBack
        return [AutotuneDecision(
            at: now, action: .rolledBack, reason: regression.reason,
            detail: regression.detail + (dryRun ? " Would roll back to the previous values. \(Self.dryRunNote)" : " Rolled back to the previous values."),
            targets: pending.targets.map { AutotuneTarget(key: $0.key, from: $0.to, to: $0.from) }, evidence: evidence
        )]
    }

    /// Saves the block before the write, so a crash between them can never re-apply the rejected value. Nil when written.
    private func writeRollback(
        _ pending: AutotunePending, limits: AutotuneSettings, saving rolledBack: AutotuneState, restoring state: AutotuneState,
        skipped: (String, String) -> AutotuneDecision
    ) -> AutotuneDecision? {
        guard !switchedOff else {
            return offDuringPass(pending.targets)
        }
        guard settings.autotune == limits, pending.targets.allSatisfy({ currentValue($0.key) == $0.to }) else {
            return skipped("limitsChanged", "The limits or the value changed while this run decided; the next run judges it again.")
        }
        do {
            try store.save(rolledBack)
        } catch {
            return skipped("stateUnwritable", "The controller's state could not be saved, so nothing was rolled back; it is tried again next run.")
        }
        let written = settingsSet(pending.targets.flatMap { [$0.key, $0.from] })
        guard ControlJSON.isOK(written) else {
            try? store.save(state)
            return skipped("refused", "The rollback was refused and is tried again next run: \(ControlJSON.errorMessage(written))")
        }
        return nil
    }

    /// A rollback restores the controller's own starting value. Only limits the operator changed since the change can
    /// forbid it: the value must be outside today's limits and have been inside the ones the change was made under.
    private func rollbackForbidden(_ pending: AutotunePending, now limits: AutotuneSettings) async -> String? {
        let applied = pending.limits ?? limits
        for target in pending.targets {
            guard let outside = await outsideLimits([(target.key, target.from)], limits, listed: false) else {
                continue
            }
            if !Self.hasLimits(target.key, limits) {
                return outside
            }
            if await outsideLimits([(target.key, target.from)], applied, listed: false) == nil {
                return "\(outside), which the limits allowed when the change was made"
            }
        }
        return nil
    }

    private static func hasLimits(_ key: String, _ guardrails: AutotuneSettings) -> Bool {
        if key.hasSuffix(".count") {
            return (key.hasPrefix("macOS.") ? guardrails.macOSCount : guardrails.linuxCount) != nil
        }
        return guardrails.vcpus != nil || guardrails.memoryGiB != nil
    }

    /// Runners take their template's name unless the pool has a custom one, so a template change renames them. Jobs on
    /// the runners of either template are this Mac's, although import attributes them only by the current name.
    private func templateRunnerPrefixes(_ pending: AutotunePending) -> [String: [String]] {
        var prefixes: [String: [String]] = [:]
        for target in pending.targets {
            guard let pool = RunnerPool.allCases.first(where: { target.key == "\($0.rawValue).template" }),
                  settings[pool: pool, \.runnerName].trimmingCharacters(in: .whitespaces).isEmpty else {
                continue
            }
            prefixes[pool.rawValue] = [target.from, target.to].filter { !$0.isEmpty }.map { $0 + "-" }
        }
        return prefixes
    }

    static func iso(_ date: Date) -> String {
        ISO8601DateFormatter().string(from: date)
    }
}

/// This Mac's finished jobs of the changed pools, before the change and during its holdout.
struct HoldoutComparison {
    var before: [JobRecord]
    var after: [JobRecord]

    /// Finished jobs a runner of this Mac took for the changed pools, by when they were created. `runnerPrefixes` names,
    /// per pool, runner names that are this Mac's too.
    init(_ pending: AutotunePending, jobs: [JobRecord], runnerPrefixes: [String: [String]] = [:]) {
        let length = pending.holdoutEndsAt.timeIntervalSince(pending.appliedAt)
        let start = pending.appliedAt.addingTimeInterval(-length)
        let finished = jobs.filter { job in
            guard job.status == .completed, let pool = job.pool?.rawValue, pending.pools.contains(pool) else {
                return false
            }
            return job.ranHere || (runnerPrefixes[pool] ?? []).contains { prefix in Self.runner(job.runnerName, isNumbered: prefix) }
        }
        before = finished.filter { $0.createdAt >= start && $0.createdAt < pending.appliedAt }
        after = finished.filter { $0.createdAt >= pending.appliedAt && $0.createdAt < pending.holdoutEndsAt }
    }

    struct Regression {
        var reason: String
        var detail: String
    }

    var evidence: [AuditEvidence] {
        var rows = [
            AuditEvidence(metric: "jobsBefore", value: Double(before.count)),
            AuditEvidence(metric: "jobsDuring", value: Double(after.count))
        ]
        if let wait = Self.queueWait(before) {
            rows.append(AuditEvidence(metric: "queueWaitP75SecondsBefore", value: wait))
        }
        if let wait = Self.queueWait(after) {
            rows.append(AuditEvidence(metric: "queueWaitP75SecondsDuring", value: wait))
        }
        if let rate = Self.failureRate(before) {
            rows.append(AuditEvidence(metric: "failureRateBefore", value: rate))
        }
        if let rate = Self.failureRate(after) {
            rows.append(AuditEvidence(metric: "failureRateDuring", value: rate))
        }
        rows.append(AuditEvidence(metric: "failedJobsDuring", value: Double(Self.failed(after))))
        return rows
    }

    var isThin: Bool {
        before.count < ControlCommands.autotuneMinimumJobs || after.count < ControlCommands.autotuneMinimumJobs
    }

    /// Enough jobs finished before the change, and far fewer during it: the pool may have stopped taking jobs.
    var throughputDropped: Bool {
        before.count >= ControlCommands.autotuneMinimumJobs && after.count < ControlCommands.autotuneMinimumJobs
            && Double(after.count) < Double(before.count) * ControlCommands.autotuneThroughputDropShare
    }

    func keptDetail(percent: Int) -> String {
        guard isThin else {
            return "Queue wait and failure rate stayed within \(percent)% of the period before, so the change is kept."
        }
        return "Too few finished jobs to judge the change (\(before.count) before, \(after.count) during the holdout; "
            + "\(ControlCommands.autotuneMinimumJobs) each are needed), so it is kept."
    }

    /// Nil when there is no regression, or too few jobs to call one.
    func regression(percent: Int) -> Regression? {
        if throughputDropped {
            return Regression(
                reason: "throughputDrop",
                detail: "\(after.count) jobs finished during the holdout against \(before.count) in the same time before it."
            )
        }
        guard !isThin,
              let waitBefore = Self.queueWait(before), let waitAfter = Self.queueWait(after),
              let failedBefore = Self.failureRate(before), let failedAfter = Self.failureRate(after) else {
            return nil
        }
        let factor = 1 + Double(percent) / 100
        if waitAfter > max(waitBefore, Double(ControlCommands.autotuneQueueFloorSeconds)) * factor {
            return Regression(
                reason: "queueWaitRegression",
                detail: "Queue wait at p75 rose from \(Int(waitBefore.rounded())) s to \(Int(waitAfter.rounded())) s during the "
                    + "holdout, more than \(percent)% worse."
            )
        }
        let baseline = max(failedBefore, ControlCommands.autotuneFailureFloor)
        let extra = Double(Self.failed(after)) - baseline * Double(after.count)
        if failedAfter > baseline * factor, extra >= Double(ControlCommands.autotuneMinimumExtraFailures) {
            return Regression(
                reason: "failureRateRegression",
                detail: "The failure rate rose from \(Int((failedBefore * 100).rounded()))% to \(Int((failedAfter * 100).rounded()))% "
                    + "during the holdout, more than \(percent)% worse."
            )
        }
        return nil
    }

    static func runner(_ name: String?, isNumbered prefix: String) -> Bool {
        guard let name, name.hasPrefix(prefix) else {
            return false
        }
        let index = name.dropFirst(prefix.count)
        return !index.isEmpty && index.allSatisfy(\.isNumber)
    }

    /// Only jobs that started have a queue wait; a job that never started still counts towards the failure rate.
    static func queueWait(_ jobs: [JobRecord]) -> Double? {
        let waits = jobs.compactMap { job in job.startedAt.map { max(0, $0.timeIntervalSince(job.createdAt)) } }.sorted()
        return TelemetryAnalytics.nearestRank(ControlCommands.autotuneQueueQuantile, of: waits).map { (($0 * 10).rounded() / 10) + 0 }
    }

    static func failed(_ jobs: [JobRecord]) -> Int {
        jobs.filter { $0.outcome == .failed }.count
    }

    static func failureRate(_ jobs: [JobRecord]) -> Double? {
        guard !jobs.isEmpty else {
            return nil
        }
        return ((Double(failed(jobs)) / Double(jobs.count)) * 1_000).rounded() / 1_000
    }
}
