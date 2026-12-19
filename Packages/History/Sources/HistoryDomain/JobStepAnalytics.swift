import Foundation
import VirtualMachineDomain

/// Filters shared by `analytics steps` and `analytics tests`.
public struct AnalyticsFilter: Equatable, Sendable {
    public var repository: String?
    public var workflow: String?
    public var jobName: String?
    public var since: Date?

    public init(repository: String? = nil, workflow: String? = nil, jobName: String? = nil, since: Date? = nil) {
        self.repository = repository
        self.workflow = workflow
        self.jobName = jobName
        self.since = since
    }

    public func matches(_ job: JobRecord) -> Bool {
        if let repository, job.repository != repository {
            return false
        }
        if let workflow, job.workflow != workflow {
            return false
        }
        if let jobName, job.name != jobName {
            return false
        }
        if let since {
            let stamp = job.completedAt ?? job.startedAt ?? job.createdAt
            if stamp < since {
                return false
            }
        }
        return true
    }
}

public struct DurationPercentiles: Equatable, Sendable {
    public var p50: TimeInterval?
    public var p90: TimeInterval?

    public init(p50: TimeInterval?, p90: TimeInterval?) {
        self.p50 = p50
        self.p90 = p90
    }

    public static func of(_ values: [TimeInterval]) -> Self {
        let sorted = values.sorted()
        return Self(
            p50: PoolHistory.nearestRank(0.5, of: sorted),
            p90: PoolHistory.nearestRank(0.9, of: sorted)
        )
    }
}

public struct WaitPartSummary: Equatable, Sendable {
    public var totalSeconds: TimeInterval
    public var p50: TimeInterval?
    public var p90: TimeInterval?
    public var unknown: Int

    public init(totalSeconds: TimeInterval, p50: TimeInterval?, p90: TimeInterval?, unknown: Int) {
        self.totalSeconds = totalSeconds
        self.p50 = p50
        self.p90 = p90
        self.unknown = unknown
    }
}

public struct PoolWaitSummary: Equatable, Sendable {
    public var pool: String
    public var jobs: Int
    public var upstream: WaitPartSummary
    public var queue: WaitPartSummary
    public var provisioning: WaitPartSummary

    public init(pool: String, jobs: Int, upstream: WaitPartSummary, queue: WaitPartSummary, provisioning: WaitPartSummary) {
        self.pool = pool
        self.jobs = jobs
        self.upstream = upstream
        self.queue = queue
        self.provisioning = provisioning
    }
}

public struct StepAnalyticsRow: Equatable, Sendable {
    public var name: String
    public var number: Int
    public var jobs: Int
    public var duration: DurationPercentiles
    public var shareOfJobTime: DurationPercentiles
    public var slowest: Bool

    public init(
        name: String, number: Int, jobs: Int, duration: DurationPercentiles,
        shareOfJobTime: DurationPercentiles, slowest: Bool
    ) {
        self.name = name
        self.number = number
        self.jobs = jobs
        self.duration = duration
        self.shareOfJobTime = shareOfJobTime
        self.slowest = slowest
    }
}

public struct StepAnalyticsSummary: Equatable, Sendable {
    public var jobs: Int
    public var steps: [StepAnalyticsRow]
    public var waits: [PoolWaitSummary]

    public init(jobs: Int, steps: [StepAnalyticsRow], waits: [PoolWaitSummary]) {
        self.jobs = jobs
        self.steps = steps
        self.waits = waits
    }
}

public struct TestFailureRow: Equatable, Sendable {
    public var name: String
    public var failures: Int
    public var jobs: Int

    public init(name: String, failures: Int, jobs: Int) {
        self.name = name
        self.failures = failures
        self.jobs = jobs
    }
}

public struct SlowTestRow: Equatable, Sendable {
    public var name: String
    public var duration: DurationPercentiles
    public var runs: Int

    public init(name: String, duration: DurationPercentiles, runs: Int) {
        self.name = name
        self.duration = duration
        self.runs = runs
    }
}

public struct TestAnalyticsSummary: Equatable, Sendable {
    public var jobs: Int
    public var jobsWithTestData: Int
    public var jobsWithoutTestData: Int
    public var total: Int
    public var passed: Int
    public var failed: Int
    public var skipped: Int
    public var failures: [TestFailureRow]
    public var repeatedlyFailing: [TestFailureRow]
    public var slowest: [SlowTestRow]
    public var waits: [PoolWaitSummary]

    public init(
        jobs: Int, jobsWithTestData: Int, jobsWithoutTestData: Int,
        total: Int, passed: Int, failed: Int, skipped: Int,
        failures: [TestFailureRow], repeatedlyFailing: [TestFailureRow],
        slowest: [SlowTestRow], waits: [PoolWaitSummary]
    ) {
        self.jobs = jobs
        self.jobsWithTestData = jobsWithTestData
        self.jobsWithoutTestData = jobsWithoutTestData
        self.total = total
        self.passed = passed
        self.failed = failed
        self.skipped = skipped
        self.failures = failures
        self.repeatedlyFailing = repeatedlyFailing
        self.slowest = slowest
        self.waits = waits
    }
}

/// Aggregates stored step timings, JUnit summaries and wait decomposition for the analytics commands.
public enum JobHistoryAnalytics {
    public static let slowestStepCount = 3
    public static let slowestTestCount = 10

    public static func steps(in ledger: JobHistoryLedger, filter: AnalyticsFilter) -> StepAnalyticsSummary {
        let jobs = ledger.jobs.filter(filter.matches)
        let waits = JobWaitDecomposition.waits(in: ledger)
        var grouped: [StepKey: StepAccum] = [:]
        for job in jobs {
            let occupied = job.occupiedSeconds
            for step in job.steps {
                let key = StepKey(name: step.name, number: step.number)
                var accum = grouped[key] ?? StepAccum()
                accum.jobs += 1
                if let duration = step.durationSeconds {
                    accum.durations.append(duration)
                    if let occupied, occupied > 0 {
                        accum.shares.append(duration / occupied)
                    }
                }
                grouped[key] = accum
            }
        }
        var rows = grouped.map { key, accum in
            StepAnalyticsRow(
                name: key.name,
                number: key.number,
                jobs: accum.jobs,
                duration: .of(accum.durations),
                shareOfJobTime: .of(accum.shares),
                slowest: false
            )
        }
        .sorted { lhs, rhs in
            if lhs.number != rhs.number {
                return lhs.number < rhs.number
            }
            return lhs.name < rhs.name
        }
        let ranked = rows.compactMap(\.duration.p90).sorted(by: >)
        let cutoff = ranked.prefix(slowestStepCount).last
        if let cutoff {
            for index in rows.indices where (rows[index].duration.p90 ?? -1) >= cutoff {
                rows[index].slowest = true
            }
        }
        return StepAnalyticsSummary(jobs: jobs.count, steps: rows, waits: poolWaits(jobs: jobs, waits: waits))
    }

    public static func tests(in ledger: JobHistoryLedger, filter: AnalyticsFilter) -> TestAnalyticsSummary {
        let jobs = ledger.jobs.filter(filter.matches)
        let waits = JobWaitDecomposition.waits(in: ledger)
        let counted = countTests(in: jobs)
        return TestAnalyticsSummary(
            jobs: jobs.count,
            jobsWithTestData: counted.withData,
            jobsWithoutTestData: jobs.count - counted.withData,
            total: counted.total,
            passed: counted.passed,
            failed: counted.failed,
            skipped: counted.skipped,
            failures: counted.failures,
            repeatedlyFailing: counted.failures.filter { $0.failures >= 2 },
            slowest: counted.slowest,
            waits: poolWaits(jobs: jobs, waits: waits)
        )
    }
}

private extension JobHistoryAnalytics {
    struct StepKey: Hashable {
        var name: String
        var number: Int
    }

    struct StepAccum {
        var jobs = 0
        var durations: [TimeInterval] = []
        var shares: [TimeInterval] = []
    }

    struct CountedTests {
        var withData = 0
        var total = 0
        var passed = 0
        var failed = 0
        var skipped = 0
        var failures: [TestFailureRow] = []
        var slowest: [SlowTestRow] = []
    }

    static func countTests(in jobs: [JobRecord]) -> CountedTests {
        var counted = CountedTests()
        var failureJobs: [String: Set<Int>] = [:]
        var durations: [String: [TimeInterval]] = [:]
        for job in jobs {
            guard let tests = job.tests else {
                continue
            }
            counted.withData += 1
            counted.total += tests.total
            counted.passed += tests.passed
            counted.failed += tests.failed
            counted.skipped += tests.skipped
            for name in tests.failing {
                failureJobs[name, default: []].insert(job.jobID)
            }
            for slow in tests.slowest {
                durations[slow.name, default: []].append(slow.durationSeconds)
            }
        }
        counted.failures = failureJobs
            .map { TestFailureRow(name: $0.key, failures: $0.value.count, jobs: $0.value.count) }
            .sorted { lhs, rhs in
                if lhs.failures != rhs.failures {
                    return lhs.failures > rhs.failures
                }
                return lhs.name < rhs.name
            }
        counted.slowest = Array(
            durations
                .map { SlowTestRow(name: $0.key, duration: .of($0.value), runs: $0.value.count) }
                .sorted { lhs, rhs in
                    let left = lhs.duration.p90 ?? lhs.duration.p50 ?? 0
                    let right = rhs.duration.p90 ?? rhs.duration.p50 ?? 0
                    if left != right {
                        return left > right
                    }
                    return lhs.name < rhs.name
                }
                .prefix(slowestTestCount)
        )
        return counted
    }

    static func poolWaits(jobs: [JobRecord], waits: [Int: JobWait]) -> [PoolWaitSummary] {
        RunnerPool.allCases.map { pool in
            let poolJobs = jobs.filter { $0.pool == pool }
            let parts = poolJobs.compactMap { waits[$0.jobID] }
            return PoolWaitSummary(
                pool: pool.rawValue,
                jobs: poolJobs.count,
                upstream: summarize(parts.map(\.upstream)),
                queue: summarize(parts.map(\.queue)),
                provisioning: summarize(parts.map(\.provisioning))
            )
        }
    }

    static func summarize(_ parts: [WaitPart]) -> WaitPartSummary {
        let known = parts.compactMap(\.seconds)
        let percentiles = DurationPercentiles.of(known)
        return WaitPartSummary(
            totalSeconds: known.reduce(0, +),
            p50: percentiles.p50,
            p90: percentiles.p90,
            unknown: parts.filter { $0.seconds == nil }.count
        )
    }
}
