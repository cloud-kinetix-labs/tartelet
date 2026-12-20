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
        let imported = importProblem.map { " Job history could not be imported (\($0)), so this used the jobs already stored." } ?? ""
        let comparison = await compare(pending)
        var evidence = comparison.evidence
        evidence.append(AuditEvidence(metric: "regressionPercent", value: Double(guardrails.regressionPercent)))
        guard let regression = comparison.regression(percent: guardrails.regressionPercent) else {
            state.pending = nil
            return [AutotuneDecision(
                at: now, action: .kept, reason: comparison.isThin ? "insufficientEvidence" : "noRegression",
                detail: comparison.keptDetail(percent: guardrails.regressionPercent) + imported, targets: pending.targets, evidence: evidence
            )]
        }
        if let moved = pending.targets.first(where: { currentValue($0.key) != $0.to }) {
            state.pending = nil
            return [AutotuneDecision(
                at: now, action: .kept, reason: "changedSince",
                detail: "\(regression.detail) But \(moved.key) is now \(currentValue(moved.key) ?? "unset"), not the \(moved.to) applied, "
                    + "so someone changed it since and it is left alone.",
                targets: pending.targets, evidence: evidence
            )]
        }
        if !dryRun {
            guard !switchedOff else {
                return [offDuringPass(pending.targets)]
            }
            let written = settingsSet(pending.targets.flatMap { [$0.key, $0.from] })
            guard ControlJSON.isOK(written) else {
                return [AutotuneDecision(
                    at: now, action: .skipped, reason: "refused",
                    detail: "\(regression.detail) The rollback was refused and is tried again next run: \(ControlJSON.errorMessage(written))",
                    targets: pending.targets, evidence: evidence
                )]
            }
        }
        state.pending = nil
        for target in pending.targets {
            state.lastChanged[target.key] = now
            state.blocked[target.key, default: []].append(target.to)
        }
        return [AutotuneDecision(
            at: now, action: .rolledBack, reason: regression.reason,
            detail: regression.detail + " Rolled back to the previous values." + imported,
            targets: pending.targets.map { AutotuneTarget(key: $0.key, from: $0.to, to: $0.from) }, evidence: evidence
        )]
    }

    private func compare(_ pending: AutotunePending) async -> HoldoutComparison {
        let length = pending.holdoutEndsAt.timeIntervalSince(pending.appliedAt)
        let start = pending.appliedAt.addingTimeInterval(-length)
        let jobs = await savedJobs().jobs.filter { job in
            job.ranHere && job.startedAt != nil && job.completedAt != nil
                && pending.pools.contains(job.pool?.rawValue ?? "")
        }
        return HoldoutComparison(
            before: jobs.filter { $0.createdAt >= start && $0.createdAt < pending.appliedAt },
            after: jobs.filter { $0.createdAt >= pending.appliedAt && $0.createdAt < pending.holdoutEndsAt }
        )
    }

    static func iso(_ date: Date) -> String {
        ISO8601DateFormatter().string(from: date)
    }
}

/// This Mac's finished jobs of the changed pools, before the change and during its holdout.
struct HoldoutComparison {
    var before: [JobRecord]
    var after: [JobRecord]

    struct Regression {
        var reason: String
        var detail: String
    }

    var evidence: [AuditEvidence] {
        var rows = [
            AuditEvidence(metric: "jobsBefore", value: Double(before.count)),
            AuditEvidence(metric: "jobsDuring", value: Double(after.count))
        ]
        if let wait = Self.queueP90(before) {
            rows.append(AuditEvidence(metric: "queueWaitP90SecondsBefore", value: wait))
        }
        if let wait = Self.queueP90(after) {
            rows.append(AuditEvidence(metric: "queueWaitP90SecondsDuring", value: wait))
        }
        if let rate = Self.failureRate(before) {
            rows.append(AuditEvidence(metric: "failureRateBefore", value: rate))
        }
        if let rate = Self.failureRate(after) {
            rows.append(AuditEvidence(metric: "failureRateDuring", value: rate))
        }
        return rows
    }

    var isThin: Bool {
        before.count < ControlCommands.autotuneMinimumJobs || after.count < ControlCommands.autotuneMinimumJobs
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
        guard !isThin,
              let waitBefore = Self.queueP90(before), let waitAfter = Self.queueP90(after),
              let failedBefore = Self.failureRate(before), let failedAfter = Self.failureRate(after) else {
            return nil
        }
        let factor = 1 + Double(percent) / 100
        if waitAfter > max(waitBefore, Double(ControlCommands.autotuneQueueFloorSeconds)) * factor {
            return Regression(
                reason: "queueWaitRegression",
                detail: "Queue wait at p90 rose from \(Int(waitBefore.rounded())) s to \(Int(waitAfter.rounded())) s during the "
                    + "holdout, more than \(percent)% worse."
            )
        }
        if failedAfter > max(failedBefore, ControlCommands.autotuneFailureFloor) * factor {
            return Regression(
                reason: "failureRateRegression",
                detail: "The failure rate rose from \(Int((failedBefore * 100).rounded()))% to \(Int((failedAfter * 100).rounded()))% "
                    + "during the holdout, more than \(percent)% worse."
            )
        }
        return nil
    }

    static func queueP90(_ jobs: [JobRecord]) -> Double? {
        let waits = jobs.compactMap { job in job.startedAt.map { max(0, $0.timeIntervalSince(job.createdAt)) } }.sorted()
        return TelemetryAnalytics.nearestRank(0.9, of: waits).map { (($0 * 10).rounded() / 10) + 0 }
    }

    static func failureRate(_ jobs: [JobRecord]) -> Double? {
        guard !jobs.isEmpty else {
            return nil
        }
        let failed = jobs.filter { $0.conclusion == "failure" }.count
        return ((Double(failed) / Double(jobs.count)) * 1_000).rounded() / 1_000
    }
}
