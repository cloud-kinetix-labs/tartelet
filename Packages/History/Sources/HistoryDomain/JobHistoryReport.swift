import Foundation
import VirtualMachineDomain

/// Observed demand per pool over the period every participating repository was read completely.
/// Delays run from job creation to start: GitHub does not report when a job became eligible, so
/// creation is a proxy that can include waiting on other jobs.
public struct JobHistoryReport: Equatable, Sendable {
    public enum State: Equatable, Sendable {
        case notImported
        case permissionNotGranted
        case failed(String)
        case partial
        case complete
    }

    public let state: State
    public let lastImport: Date?
    public let coverage: DateInterval?
    /// Repositories read completely over the coverage period.
    public let repositories: [String]
    public let pools: [PoolHistory]
    /// Why the figures are incomplete, most fundamental first.
    public let gaps: [HistoryGap]
    /// Peaks among resource samples taken before starts in the period; nil when none were taken.
    public let resources: ResourcePeaks?

    public subscript(pool: RunnerPool) -> PoolHistory {
        pools.first { $0.pool == pool } ?? PoolHistory(pool: pool)
    }

    public init(ledger: JobHistoryLedger, now: Date) {
        let window = DateInterval(start: now.addingTimeInterval(-JobHistoryLedger.window), end: now)
        let coverage = Self.commonCoverage(ledger.coverage.values, within: window)
        let counted = coverage.map { coverage in ledger.jobs.filter { coverage.contains($0.createdAt) } } ?? []
        let availabilitySpan = Self.availabilitySpan(coverage: coverage, window: window, recordingSince: ledger.recordingSince)
        state = Self.state(ledger.lastImport?.outcome)
        lastImport = ledger.lastImport?.date
        self.coverage = coverage
        repositories = coverage == nil ? [] : ledger.coverage.keys.sorted()
        pools = RunnerPool.allCases.map { pool in
            var history = PoolHistory(pool: pool, jobs: counted.filter { $0.pool == pool })
            history.availability = availabilitySpan.map { PoolAvailability(ledger.lifecycle.filter { $0.pool == pool }, span: $0) }
            return history
        }
        resources = ResourcePeaks(ledger.resources, within: availabilitySpan ?? window)
        var gaps = Self.importGaps(ledger.lastImport?.outcome)
        if let coverage, coverage.duration < window.duration - 60 {
            gaps.append(.shortCoverage(coverage.duration))
        }
        let ambiguous = counted.filter { $0.pool == nil }.count
        if ambiguous > 0 {
            gaps.append(.ambiguousEligibility(ambiguous))
        }
        let unfinished = counted.filter { $0.status != .completed }.count
        if unfinished > 0 {
            gaps.append(.unfinished(unfinished))
        }
        if let availabilitySpan {
            if ledger.recordingSince > (coverage ?? window).start {
                gaps.append(.availabilityRecordedSince(availabilitySpan.start))
            }
            for pool in pools {
                if let discontinuities = pool.availability?.discontinuities, discontinuities > 0 {
                    gaps.append(.discontinuity(pool.pool, discontinuities))
                }
                if let offline = pool.availability?.offlineSeconds, offline > 0 {
                    gaps.append(.offline(pool.pool, offline))
                }
            }
        } else {
            gaps.append(.availabilityNotRecorded)
        }
        self.gaps = gaps
    }
}

public struct PoolHistory: Equatable, Sendable {
    public let pool: RunnerPool
    /// Successful or failed attempts with an assigned runner and a positive duration.
    public private(set) var jobs = 0
    public private(set) var runnerSeconds: TimeInterval = 0
    public private(set) var medianDelay: TimeInterval?
    public private(set) var p90Delay: TimeInterval?
    public private(set) var outcomes: [AttemptOutcome: Int] = [:]
    /// Cancelled after a runner took them; their occupied time is not part of `runnerSeconds`.
    public private(set) var cancelledAfterAssignment = 0
    public private(set) var cancelledSeconds: TimeInterval = 0
    public private(set) var ranHere = 0
    /// Nil when no lifecycle events cover the period.
    public internal(set) var availability: PoolAvailability?

    init(pool: RunnerPool) {
        self.pool = pool
    }

    init(pool: RunnerPool, jobs records: [JobRecord]) {
        self.pool = pool
        var delays: [TimeInterval] = []
        for record in records {
            outcomes[record.outcome, default: 0] += 1
            if record.ranHere {
                ranHere += 1
            }
            let occupied = record.occupiedSeconds ?? 0
            switch record.outcome {
            case .succeeded, .failed:
                guard record.runnerName != nil, occupied > 0, let startedAt = record.startedAt else {
                    continue
                }
                jobs += 1
                runnerSeconds += occupied
                delays.append(max(0, startedAt.timeIntervalSince(record.createdAt)))
            case .cancelled where record.runnerName != nil:
                cancelledAfterAssignment += 1
                cancelledSeconds += max(0, occupied)
            default:
                break
            }
        }
        delays.sort()
        medianDelay = Self.nearestRank(0.5, of: delays)
        p90Delay = Self.nearestRank(0.9, of: delays)
    }

    /// The smallest value with at least `quantile` of the sample at or below it.
    static func nearestRank(_ quantile: Double, of sorted: [TimeInterval]) -> TimeInterval? {
        guard !sorted.isEmpty else {
            return nil
        }
        let rank = Int((quantile * Double(sorted.count)).rounded(.up))
        return sorted[min(max(rank, 1), sorted.count) - 1]
    }
}

public enum HistoryGap: Equatable, Sendable {
    case notImported
    case permissionNotGranted
    case importFailed(String)
    case repositoryNotFound(String)
    case repositoryPermission(String)
    case repositoryIncomplete(String)
    case truncated(String)
    /// The period every repository was read completely is shorter than the 28-day window.
    case shortCoverage(TimeInterval)
    case ambiguousEligibility(Int)
    case unfinished(Int)
    case availabilityNotRecorded
    case availabilityRecordedSince(Date)
    case discontinuity(RunnerPool, Int)
    case offline(RunnerPool, TimeInterval)
}

private extension JobHistoryReport {
    static func commonCoverage(_ intervals: some Collection<DateInterval>, within window: DateInterval) -> DateInterval? {
        guard !intervals.isEmpty else {
            return nil
        }
        let start = max(intervals.map(\.start).max() ?? window.start, window.start)
        let end = min(intervals.map(\.end).min() ?? window.end, window.end)
        return start < end ? DateInterval(start: start, end: end) : nil
    }

    static func availabilitySpan(coverage: DateInterval?, window: DateInterval, recordingSince: Date) -> DateInterval? {
        let span = coverage ?? window
        let start = max(span.start, recordingSince)
        return start < span.end ? DateInterval(start: start, end: span.end) : nil
    }

    static func state(_ outcome: ImportOutcome?) -> State {
        switch outcome {
        case nil:
            .notImported
        case .complete:
            .complete
        case .partial:
            .partial
        case .permissionNotGranted:
            .permissionNotGranted
        case let .failed(reason):
            .failed(reason)
        }
    }

    static func importGaps(_ outcome: ImportOutcome?) -> [HistoryGap] {
        switch outcome {
        case nil:
            return [.notImported]
        case .complete:
            return []
        case .permissionNotGranted:
            return [.permissionNotGranted]
        case let .failed(reason):
            return [.importFailed(reason)]
        case let .partial(problems):
            return problems.map { problem in
                switch problem.kind {
                case .notFound:
                    .repositoryNotFound(problem.repository)
                case .permissionNotGranted:
                    .repositoryPermission(problem.repository)
                case .incomplete:
                    .repositoryIncomplete(problem.repository)
                case .truncated:
                    .truncated(problem.repository)
                }
            }
        }
    }
}
