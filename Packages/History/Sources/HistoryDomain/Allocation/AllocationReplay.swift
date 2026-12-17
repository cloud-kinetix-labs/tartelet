import Foundation
import VirtualMachineDomain

/// The history a replay reads: measured jobs, when each pool was unavailable, and what is missing.
public struct AllocationHistory: Equatable, Sendable {
    public let coverage: DateInterval?
    public let report: JobHistoryReport
    let jobs: [RunnerPool: [ReplayJob]]
    /// Periods the pool could start nothing; nil when lifecycle events do not cover the period.
    let unavailable: [RunnerPool: [DateInterval]]?
    let ambiguousJobs: Int
    let ranElsewhere: [RunnerPool: Int]

    public init(ledger: JobHistoryLedger, now: Date) {
        report = JobHistoryReport(ledger: ledger, now: now)
        coverage = report.coverage
        guard let coverage else {
            jobs = [:]
            unavailable = nil
            ambiguousJobs = 0
            ranElsewhere = [:]
            return
        }
        var jobs: [RunnerPool: [ReplayJob]] = [:]
        var ranElsewhere: [RunnerPool: Int] = [:]
        for record in ledger.jobs {
            guard let pool = record.pool, let job = ReplayJob(record, coverage: coverage) else {
                continue
            }
            jobs[pool, default: []].append(job)
            if job.isMeasured, !record.ranHere {
                ranElsewhere[pool, default: 0] += 1
            }
        }
        self.jobs = jobs.mapValues { $0.sorted(by: ReplayJob.order) }
        self.ranElsewhere = ranElsewhere
        ambiguousJobs = ledger.jobs.filter { $0.pool == nil && coverage.contains($0.createdAt) }.count
        if ledger.recordingSince <= coverage.start {
            unavailable = Dictionary(uniqueKeysWithValues: RunnerPool.allCases.map { pool in
                (pool, Self.unavailable(ledger.lifecycle.filter { $0.pool == pool }, within: coverage))
            })
        } else {
            unavailable = nil
        }
    }

    func measuredJobs(_ pool: RunnerPool, in window: DateInterval) -> Int {
        (jobs[pool] ?? []).filter { $0.isMeasured && window.containsArrival($0.arrival) }.count
    }

    /// Offline periods, plus any gap after a start that was never seen stopping, merged and in order.
    static func unavailable(_ records: [LifecycleRecord], within span: DateInterval) -> [DateInterval] {
        var online: [DateInterval] = []
        var onlineSince: Date?
        var last: Date?
        for record in records.sorted(by: { $0.date < $1.date }) where record.date <= span.end {
            switch record.event.kind {
            case .fleetStarted:
                if let since = onlineSince, let last {
                    online.append(DateInterval(start: since, end: max(since, last)))
                }
                onlineSince = record.date
            case .fleetStopped:
                if let since = onlineSince {
                    online.append(DateInterval(start: since, end: record.date))
                }
                onlineSince = nil
            default:
                break
            }
            last = record.date
        }
        if let since = onlineSince {
            online.append(DateInterval(start: since, end: span.end))
        }
        var gaps: [DateInterval] = []
        var cursor = span.start
        for interval in online.sorted(by: { $0.start < $1.start }) where interval.end > cursor {
            if interval.start > cursor {
                gaps.append(DateInterval(start: cursor, end: min(interval.start, span.end)))
            }
            cursor = max(cursor, interval.end)
        }
        if cursor < span.end {
            gaps.append(DateInterval(start: cursor, end: span.end))
        }
        return gaps.filter { $0.duration > 0 }
    }

    static func discontinuities(_ records: [LifecycleRecord], within span: DateInterval) -> Int {
        var online = false
        var count = 0
        for record in records.sorted(by: { $0.date < $1.date }) where record.date <= span.end {
            if record.event.kind == .fleetStarted {
                if online, record.date >= span.start {
                    count += 1
                }
                online = true
            } else if record.event.kind == .fleetStopped {
                online = false
            }
        }
        return count
    }
}

/// One attempt as the replay sees it. A measured job succeeded or failed on an assigned runner with a
/// positive duration, exactly the jobs the history table counts. A job already running when coverage
/// begins occupies a slot from its observed start but has no wait of its own.
struct ReplayJob: Equatable, Sendable {
    let repository: String
    let jobID: Int
    let arrival: Date
    let duration: TimeInterval
    let observedWait: TimeInterval
    let isMeasured: Bool

    init?(_ record: JobRecord, coverage: DateInterval) {
        guard record.outcome == .succeeded || record.outcome == .failed,
              record.runnerName != nil,
              let startedAt = record.startedAt,
              let duration = record.occupiedSeconds, duration > 0 else {
            return nil
        }
        repository = record.repository
        jobID = record.jobID
        self.duration = duration
        if coverage.containsArrival(record.createdAt) {
            arrival = record.createdAt
            observedWait = max(0, startedAt.timeIntervalSince(record.createdAt))
            isMeasured = true
        } else if record.createdAt < coverage.start, startedAt.addingTimeInterval(duration) > coverage.start {
            arrival = startedAt
            observedWait = 0
            isMeasured = false
        } else {
            return nil
        }
    }

    init(repository: String, jobID: Int, arrival: Date, duration: TimeInterval, observedWait: TimeInterval, isMeasured: Bool = true) {
        self.repository = repository
        self.jobID = jobID
        self.arrival = arrival
        self.duration = duration
        self.observedWait = observedWait
        self.isMeasured = isMeasured
    }

    /// Arrival, then numeric job ID, then repository: the same order whatever order rows were read in.
    static func order(_ lhs: ReplayJob, _ rhs: ReplayJob) -> Bool {
        (lhs.arrival, lhs.jobID, lhs.repository) < (rhs.arrival, rhs.jobID, rhs.repository)
    }
}

/// One pool's jobs replayed through a fixed number of slots. First come, first served, by `ReplayJob.order`;
/// each job takes the slot that frees earliest, the lowest-numbered slot on a tie. A slot is free again
/// `turnaround` after its job ends, for cleanup and the next guest's boot. Nothing starts while the pool is
/// unavailable; a job already running then finishes, as a drain lets it.
struct PoolReplay: Equatable, Sendable {
    struct Outcome: Equatable, Sendable {
        let arrival: Date
        let simulatedWait: TimeInterval
        let observedWait: TimeInterval
    }

    let outcomes: [Outcome]

    init(jobs: [ReplayJob], slots: Int, turnaround: TimeInterval, unavailable: [DateInterval]) {
        guard slots > 0 else {
            // No slot ever serves the pool: every measured job starves.
            outcomes = jobs.filter(\.isMeasured).map { Outcome(arrival: $0.arrival, simulatedWait: .infinity, observedWait: $0.observedWait) }
            return
        }
        var freeAt = Array(repeating: Date.distantPast, count: slots)
        var outcomes: [Outcome] = []
        outcomes.reserveCapacity(jobs.count)
        for job in jobs {
            var slot = 0
            for index in 1 ..< slots where freeAt[index] < freeAt[slot] {
                slot = index
            }
            let start = Self.firstAvailable(max(job.arrival, freeAt[slot]), unavailable: unavailable)
            freeAt[slot] = start.addingTimeInterval(job.duration + turnaround)
            if job.isMeasured {
                outcomes.append(Outcome(arrival: job.arrival, simulatedWait: start.timeIntervalSince(job.arrival), observedWait: job.observedWait))
            }
        }
        self.outcomes = outcomes
    }

    /// Moves a start out of any unavailable period; the periods are merged and in order.
    private static func firstAvailable(_ date: Date, unavailable: [DateInterval]) -> Date {
        var low = 0
        var high = unavailable.count
        while low < high {
            let middle = (low + high) / 2
            if unavailable[middle].end <= date {
                low = middle + 1
            } else {
                high = middle
            }
        }
        guard low < unavailable.count, unavailable[low].start <= date else {
            return date
        }
        return unavailable[low].end
    }

    func outcomes(in window: DateInterval) -> [Outcome] {
        outcomes.filter { window.containsArrival($0.arrival) }
    }
}

extension DateInterval {
    /// Half-open, so a job at a boundary belongs to exactly one window.
    func containsArrival(_ date: Date) -> Bool {
        start <= date && date < end
    }
}
