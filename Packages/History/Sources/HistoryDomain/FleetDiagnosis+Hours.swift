import Foundation

private struct WorkflowKey: Hashable, Comparable {
    var repository: String
    var workflow: String

    static func < (lhs: Self, rhs: Self) -> Bool {
        (lhs.repository, lhs.workflow) < (rhs.repository, rhs.workflow)
    }
}

// MARK: - Time-of-day capacity shifts

extension FleetEvidence {
    func timeOfDay() -> DiagnosisOutcome {
        let rules = DiagnosisRules.self
        let readings = hostHours
        let days = Set(readings.map { FleetCalendar.utc.startOfDay(for: $0.hourStart) }).count
        guard days >= rules.minimumDays else {
            return .withheld(
                .tooFewDays, "Hourly host readings cover \(days) day\(days == 1 ? "" : "s"); time-of-day advice needs \(rules.minimumDays)."
            )
        }
        let rows = jobs.filter { $0.job.queueWaitSeconds != nil }
        guard rows.count >= rules.minimumHourJobs else {
            return .withheld(.tooFewJobs, "\(rows.count) jobs have a queue wait; time-of-day advice needs \(rules.minimumHourJobs).")
        }
        var byHour: [Int: [FleetJob]] = [:]
        for row in rows {
            byHour[FleetCalendar.hour(of: row.job.createdAt), default: []].append(row)
        }
        func p90(_ hour: Int) -> Double? {
            rules.p90((byHour[hour] ?? []).compactMap(\.job.queueWaitSeconds))
        }
        func utilization(_ hour: Int) -> Double? {
            let values = readings.filter { $0.hour == hour }.compactMap(\.utilization)
            return values.isEmpty ? nil : values.reduce(0, +) / Double(values.count)
        }
        let peaks = (0 ..< 24).filter { hour in
            (byHour[hour]?.count ?? 0) >= rules.peakHourJobs && (p90(hour) ?? 0) >= rules.queueBusySeconds
        }
        let troughs = (0 ..< 24).compactMap { hour -> (Int, Double)? in
            guard let busy = utilization(hour), busy <= rules.troughUtilization,
                  byHour[hour] == nil || (p90(hour) ?? 0) <= rules.queueQuietSeconds else {
                return nil
            }
            return (hour, busy)
        }
        guard !peaks.isEmpty, !troughs.isEmpty else {
            return .noFinding(
                "\(peaks.count) hour\(peaks.count == 1 ? "" : "s") of the day queue past \(Int(rules.queueBusySeconds)) s at p90 "
                    + "and \(troughs.count) sit below \(Int(rules.troughUtilization))% busy; a shift needs both."
            )
        }
        // A workflow counts only in the busy hours where it ran and its own jobs queued; the advice names those hours alone.
        var byWorkflow: [WorkflowKey: [Int: [FleetJob]]] = [:]
        for hour in peaks {
            for row in byHour[hour] ?? [] {
                byWorkflow[WorkflowKey(repository: row.job.repository, workflow: row.job.workflow ?? ""), default: [:]][hour, default: []].append(row)
            }
        }
        let queued = byWorkflow.mapValues { hours in
            hours.filter { (rules.p90($0.value.compactMap(\.job.queueWaitSeconds)) ?? 0) >= rules.queueBusySeconds }
        }
        guard let (key, chosen) = queued.max(by: { left, right in
            (left.value.values.joined().count, right.key) < (right.value.values.joined().count, left.key)
        }), chosen.values.joined().count >= rules.peakHourJobs else {
            return .noFinding("Busy hours exist, but no single workflow queues \(rules.peakHourJobs) or more jobs in them.")
        }
        let hours = chosen.keys.sorted()
        let moved = Array(chosen.values.joined())
        let peakRows = hours.flatMap { byHour[$0] ?? [] }
        let targets = troughs.sorted { ($0.1, $0.0) < ($1.1, $1.0) }.prefix(4).map(\.0).sorted()
        let peakP90 = rules.p90(peakRows.compactMap(\.job.queueWaitSeconds)) ?? 0
        let troughBusy = targets.compactMap(utilization).reduce(0, +) / Double(targets.count)
        let remaining = Double(peakRows.count - moved.count) / Double(peakRows.count)
        let workflow = key.workflow.isEmpty ? "the unnamed workflow" : key.workflow
        return .found([DiagnosisRecommendation(
            kind: .timeOfDayShift,
            target: DiagnosisTarget(
                host: filter, repository: key.repository, workflow: key.workflow.isEmpty ? nil : key.workflow, hours: hours
            ),
            summary: "\(workflow) in \(key.repository) runs \(moved.count) of the \(peakRows.count) jobs started at "
                + "\(Self.clock(hours)) UTC, when jobs wait \(Int(peakP90.rounded())) s at p90. If it runs on a schedule, move it to "
                + "\(Self.clock(targets)) UTC, when hosts average \(Int(troughBusy.rounded()))% busy.",
            evidence: [
                DiagnosisEvidence(metric: "jobs", value: Double(rows.count)),
                DiagnosisEvidence(metric: "days", value: Double(days)),
                DiagnosisEvidence(metric: "peakJobs", value: Double(peakRows.count)),
                DiagnosisEvidence(metric: "workflowPeakJobs", value: Double(moved.count)),
                DiagnosisEvidence(metric: "peakQueueWaitP90Seconds", value: rules.round(peakP90, places: 1)),
                DiagnosisEvidence(metric: "troughUtilizationPercent", value: rules.round(troughBusy, places: 1))
            ],
            confidence: rules.confidence(
                samples: rows.count, minimum: rules.minimumHourJobs,
                strength: (peakP90 - rules.queueBusySeconds) / 480, cap: rules.timeOfDayCap
            ),
            queueWait: DiagnosisEstimate(
                metric: "peakQueueWaitP90Seconds", current: rules.round(peakP90, places: 1),
                estimated: rules.round(peakP90 * remaining, places: 1)
            ),
            utilization: nil,
            savedSeconds: rules.round(moved.compactMap(\.job.queueWaitSeconds).map { max(0, $0) }.reduce(0, +), places: 1),
            changes: [DiagnosisChange(
                name: "hoursUTC", from: .text(hours.map(String.init).joined(separator: ",")),
                to: .text(targets.map(String.init).joined(separator: ","))
            )],
            apply: DiagnosisApply(route: .workflowPR, host: nil, keys: [], command: nil)
        )])
    }

    static func clock(_ hours: [Int]) -> String {
        hours.map { String(format: "%02d:00", $0) }.joined(separator: ", ")
    }
}
