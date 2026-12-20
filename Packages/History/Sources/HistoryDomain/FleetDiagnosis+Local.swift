import Foundation

private struct JobKey: Hashable, Comparable {
    var repository: String
    var workflow: String
    var name: String

    static func < (lhs: Self, rhs: Self) -> Bool {
        (lhs.repository, lhs.workflow, lhs.name) < (rhs.repository, rhs.workflow, rhs.name)
    }
}

private struct CacheKey: Hashable, Comparable {
    var repository: String
    var key: String

    static func < (lhs: Self, rhs: Self) -> Bool {
        (lhs.repository, lhs.key) < (rhs.repository, rhs.key)
    }
}

/// This Mac's job history (step timings and JUnit summaries) and its cache and selective-execution hook reports.
struct LocalEvidence {
    let jobs: [JobRecord]
    let allJobs: [JobRecord]
    let cache: [CacheHookRecord]
    let selective: [SelectiveHookRecord]
    let historyProblem: String?
    let hookProblem: String?

    init(_ input: DiagnosisInput) {
        historyProblem = input.historyProblem
        hookProblem = input.hookProblem
        allJobs = input.localJobs
        jobs = input.localJobs.filter { $0.createdAt >= input.since }
        cache = input.cache.filter { $0.recordedAt >= input.since }
        selective = input.selective.filter { $0.recordedAt >= input.since }
    }

    /// With nothing to go on and a store that could not be read, the store is the reason, not the window.
    private var noHistory: DiagnosisOutcome {
        historyUnreadable ?? .withheld(.noJobHistory, "No imported job falls in the window. `tartelet history import` reads them from GitHub.")
    }

    private var historyUnreadable: DiagnosisOutcome? {
        historyProblem.map { problem in
            .withheld(
                .jobHistoryUnreadable,
                Self.sentence(problem) + " Tartelet moves an unreadable job-history.json aside to job-history.unreadable.json when it loads "
                    + "job history; `tartelet history import` then reads the jobs from GitHub again."
            )
        }
    }

    private var hooksUnreadable: DiagnosisOutcome? {
        hookProblem.map { problem in
            .withheld(
                .hookStoreUnreadable,
                Self.sentence(problem) + " Tartelet moves an unreadable hooks.json aside to hooks.unreadable.json when it loads hook "
                    + "reports, as any other analytics command does; hooks then collect new reports."
            )
        }
    }

    private static func sentence(_ text: String) -> String {
        text.hasSuffix(".") ? text : text + "."
    }

    private var noHooks: DiagnosisOutcome {
        hooksUnreadable ?? .withheld(
            .noHookData,
            "No cache hook report falls in the window. Hooks collect nothing until analytics.hooks.repositories or analytics.hooks.templates opt in."
        )
    }

    private var cacheGroups: [CacheKey: [CacheHookRecord]]? {
        var groups: [CacheKey: [CacheHookRecord]] = [:]
        for report in cache {
            groups[CacheKey(repository: report.repository, key: report.key), default: []].append(report)
        }
        let eligible = groups.filter { $0.value.count >= DiagnosisRules.minimumReports }
        return eligible.isEmpty ? nil : eligible
    }

    private var thinCache: DiagnosisOutcome {
        .withheld(.tooFewReports, "No cache key has \(DiagnosisRules.minimumReports) reports in the window.")
    }
}

// MARK: - Redundant runs

extension LocalEvidence {
    func redundantRuns() -> DiagnosisOutcome {
        let rules = DiagnosisRules.self
        guard !jobs.isEmpty else {
            return noHistory
        }
        guard jobs.count >= rules.minimumGroupJobs else {
            return .withheld(.tooFewJobs, "\(jobs.count) jobs in the window; duplicate-run detection needs \(rules.minimumGroupJobs).")
        }
        // A run a concurrency group cancelled, a skipped job, or an unnamed one is no evidence of a duplicate.
        var groups: [JobKey: [JobRecord]] = [:]
        for job in jobs where job.status == .completed && !["cancelled", "skipped"].contains(job.conclusion ?? "") {
            guard let name = job.name, !name.isEmpty else {
                continue
            }
            groups[JobKey(repository: job.repository, workflow: job.workflow ?? "", name: name), default: []].append(job)
        }
        let found = groups.keys.sorted().compactMap { key -> DiagnosisRecommendation? in
            let runs = (groups[key] ?? []).sorted { ($0.createdAt, $0.jobID) < ($1.createdAt, $1.jobID) }
            var pairs = 0
            var seconds = 0.0
            for (earlier, later) in zip(runs, runs.dropFirst())
                where later.runID != earlier.runID && later.createdAt.timeIntervalSince(earlier.createdAt) <= rules.duplicateGapSeconds {
                pairs += 1
                seconds += max(0, later.occupiedSeconds ?? 0)
            }
            guard pairs >= rules.minimumDuplicatePairs else {
                return nil
            }
            let name = key.name
            let workflow = key.workflow.isEmpty ? "an unnamed workflow" : key.workflow
            return DiagnosisRecommendation(
                kind: .redundantCI,
                target: DiagnosisTarget(
                    repository: key.repository, workflow: key.workflow.isEmpty ? nil : key.workflow, jobName: key.name
                ),
                summary: "\(name) in \(workflow) of \(key.repository) started again from a different workflow run within "
                    + "\(Int(rules.duplicateGapSeconds)) s, \(pairs) times. If both runs test the same commit (history keeps no commit, "
                    + "so two quick pushes look the same), a concurrency group or narrower triggers would drop the copy.",
                evidence: [
                    DiagnosisEvidence(metric: "jobs", value: Double(runs.count)),
                    DiagnosisEvidence(metric: "duplicatePairs", value: Double(pairs)),
                    DiagnosisEvidence(metric: "duplicateRunnerSeconds", value: rules.round(seconds, places: 1))
                ],
                confidence: rules.confidence(
                    samples: pairs, minimum: rules.minimumDuplicatePairs, strength: 2 * Double(pairs) / Double(runs.count),
                    cap: rules.redundantCap
                ),
                queueWait: nil,
                utilization: nil,
                savedSeconds: rules.round(seconds, places: 1),
                changes: [],
                apply: DiagnosisApply(route: .workflowPR, host: nil, keys: [], command: nil)
            )
        }
        return found.isEmpty ? .noFinding("No job started twice from different runs within \(Int(rules.duplicateGapSeconds)) s.") : .found(found)
    }
}

// MARK: - Selective tests

extension LocalEvidence {
    func selectiveTests() -> DiagnosisOutcome {
        let rules = DiagnosisRules.self
        guard !jobs.isEmpty else {
            return noHistory
        }
        let tested = jobs.filter { ($0.tests?.total ?? 0) > 0 }
        guard !tested.isEmpty else {
            return .withheld(.noTestData, "No job in the window uploaded a JUnit report with at least one test.")
        }
        let adopted = Set(selective.map(\.repository))
        let byRepository = Dictionary(grouping: tested, by: \.repository)
        let eligible = byRepository.filter { $0.value.count >= rules.minimumGroupJobs }
        guard !eligible.isEmpty else {
            return .withheld(.tooFewJobs, "No repository has \(rules.minimumGroupJobs) jobs with test reports in the window.")
        }
        // Without readable reports, a repository that already runs selective tests looks like one that does not.
        if selective.isEmpty, let hooksUnreadable {
            return hooksUnreadable
        }
        let found = eligible.keys.sorted().filter { !adopted.contains($0) }.compactMap { repository -> DiagnosisRecommendation? in
            let rows = eligible[repository] ?? []
            let passed = rows.filter { ($0.tests?.failed ?? 0) == 0 }.count
            let rate = Double(passed) / Double(rows.count)
            guard rate >= rules.passRate else {
                return nil
            }
            let tests = rows.compactMap { $0.tests.map { Double($0.total) } }
            let durations = rows.compactMap(\.occupiedSeconds)
            var evidence = [
                DiagnosisEvidence(metric: "jobsWithTests", value: Double(rows.count)),
                DiagnosisEvidence(metric: "passRatePercent", value: rules.round(rate * 100, places: 1)),
                DiagnosisEvidence(metric: "testsPerJobP50", value: rules.p50(tests) ?? 0)
            ]
            if let duration = rules.p50(durations) {
                evidence.append(DiagnosisEvidence(metric: "jobDurationP50Seconds", value: rules.round(duration, places: 1)))
            }
            return DiagnosisRecommendation(
                kind: .selectiveTests,
                target: DiagnosisTarget(repository: repository),
                summary: "\(passed) of \(rows.count) test runs in \(repository) passed every test, and it sends no selective-execution "
                    + "reports. Running only the tests a change affects, and reporting it through analytics report, would show the saving.",
                evidence: evidence,
                confidence: rules.confidence(
                    samples: rows.count, minimum: rules.minimumGroupJobs, strength: (rate - rules.passRate) / (1 - rules.passRate),
                    cap: rules.selectiveCap
                ),
                queueWait: nil,
                utilization: nil,
                savedSeconds: nil,
                changes: [],
                apply: DiagnosisApply(route: .workflowPR, host: nil, keys: [], command: nil)
            )
        }
        return found.isEmpty
            ? .noFinding("Repositories with test reports either fail tests in more than 10% of runs or already report selective execution.")
            : .found(found)
    }
}

// MARK: - Cache keys and preinstalled templates

extension LocalEvidence {
    func cacheKeys() -> DiagnosisOutcome {
        let rules = DiagnosisRules.self
        guard !cache.isEmpty else {
            return noHooks
        }
        guard let groups = cacheGroups else {
            return thinCache
        }
        let found = groups.keys.sorted().compactMap { key -> DiagnosisRecommendation? in
            let reports = groups[key] ?? []
            let rate = Double(reports.filter { $0.result == .hit }.count) / Double(reports.count)
            guard rate < rules.cacheMissRate else {
                return nil
            }
            let saves = reports.map(\.saveSeconds).reduce(0, +)
            return DiagnosisRecommendation(
                kind: .cacheKey,
                target: DiagnosisTarget(repository: key.repository, cacheKey: key.key),
                summary: "Cache \(key.key) in \(key.repository) hit on \(Int((rate * 100).rounded()))% of \(reports.count) restores. "
                    + "Check what the key hashes: a key that changes every run never hits, and its saves cost \(Int(saves.rounded())) s.",
                evidence: [
                    DiagnosisEvidence(metric: "reports", value: Double(reports.count)),
                    DiagnosisEvidence(metric: "hitRatePercent", value: rules.round(rate * 100, places: 1)),
                    DiagnosisEvidence(metric: "restoreSecondsP50", value: rules.round(rules.p50(reports.map(\.restoreSeconds)) ?? 0, places: 1)),
                    DiagnosisEvidence(metric: "saveSecondsTotal", value: rules.round(saves, places: 1))
                ],
                confidence: rules.confidence(
                    samples: reports.count, minimum: rules.minimumReports, strength: (rules.cacheMissRate - rate) / rules.cacheMissRate
                ),
                queueWait: nil,
                utilization: nil,
                savedSeconds: nil,
                changes: [],
                apply: DiagnosisApply(route: .workflowPR, host: nil, keys: [], command: nil)
            )
        }
        return found.isEmpty ? .noFinding("Every cache key with enough reports hits at least half the time.") : .found(found)
    }

    func templates() -> DiagnosisOutcome {
        let rules = DiagnosisRules.self
        guard !cache.isEmpty else {
            return noHooks
        }
        guard let groups = cacheGroups else {
            return thinCache
        }
        let pools = Dictionary(allJobs.map { (JobMatch(repository: $0.repository, jobID: $0.jobID), $0.pool) }) { first, _ in first }
        var unattributed = 0
        let found = groups.keys.sorted().compactMap { key -> DiagnosisRecommendation? in
            let reports = groups[key] ?? []
            let hits = reports.filter { $0.result == .hit }
            let rate = Double(hits.count) / Double(reports.count)
            let restore = rules.p50(reports.map(\.restoreSeconds)) ?? 0
            let persistent = Double(reports.filter(\.persistent).count) / Double(reports.count)
            let matched = reports.compactMap { pools[JobMatch(repository: $0.repository, jobID: $0.jobID)].flatMap { $0 } }
            let counted = Dictionary(grouping: matched, by: \.rawValue).mapValues(\.count)
            guard rate >= rules.cacheHitRate, restore >= rules.slowRestoreSeconds, persistent < 0.5 else {
                return nil
            }
            guard matched.count >= rules.minimumMatchedJobs, let pool = counted.max(by: { ($0.value, $1.key) < ($1.value, $0.key) })?.key else {
                unattributed += 1
                return nil
            }
            let restored = hits.map(\.restoreSeconds).reduce(0, +)
            let settingsKey = "\(pool).template"
            return DiagnosisRecommendation(
                kind: .preinstalledTemplate,
                target: DiagnosisTarget(host: FleetLedger.thisMac, pool: pool, repository: key.repository, cacheKey: key.key),
                summary: "Cache \(key.key) in \(key.repository) is restored on \(Int((rate * 100).rounded()))% of \(reports.count) jobs "
                    + "and takes \(Int(restore.rounded())) s at p50 each time. Preinstalling it in the \(pool) template would skip the restore.",
                evidence: [
                    DiagnosisEvidence(metric: "reports", value: Double(reports.count)),
                    DiagnosisEvidence(metric: "hitRatePercent", value: rules.round(rate * 100, places: 1)),
                    DiagnosisEvidence(metric: "restoreSecondsP50", value: rules.round(restore, places: 1)),
                    DiagnosisEvidence(metric: "restoreSecondsTotal", value: rules.round(restored, places: 1))
                ],
                confidence: rules.confidence(
                    samples: reports.count, minimum: rules.minimumReports, strength: (restore - rules.slowRestoreSeconds) / 90
                ),
                queueWait: nil,
                utilization: nil,
                savedSeconds: rules.round(restored, places: 1),
                changes: [DiagnosisChange(name: settingsKey, from: nil, to: .text("a template with \(key.key) preinstalled"))],
                apply: DiagnosisApply(
                    route: .settingsSet, host: FleetLedger.thisMac, keys: [settingsKey], command: "tartelet settings set \(settingsKey) TEMPLATE"
                )
            )
        }
        if found.isEmpty, unattributed > 0, let historyUnreadable {
            return historyUnreadable
        }
        if found.isEmpty, unattributed > 0 {
            return .withheld(
                .noJobHistory,
                "\(unattributed) cache key\(unattributed == 1 ? "" : "s") would qualify, but fewer than \(rules.minimumMatchedJobs) of their jobs are in "
                    + "this Mac's job history, so the pool to preinstall into is unknown. `tartelet history import` reads them."
            )
        }
        return found.isEmpty ? .noFinding("No cache key both hits 80% of the time and takes 30 s or more to restore.") : .found(found)
    }
}
