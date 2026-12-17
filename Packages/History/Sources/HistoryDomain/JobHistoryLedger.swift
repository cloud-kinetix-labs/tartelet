import Foundation
import VirtualMachineDomain

/// Everything history keeps on disk: eligible job attempts, fleet lifecycle events and which
/// periods of which repositories were read completely. Bounded to a rolling 28-day window.
public struct JobHistoryLedger: Codable, Equatable, Sendable {
    public static let window: TimeInterval = 28 * 24 * 3600
    /// Caps a runaway event source; at about four events per guest this is far more than 28 days of jobs.
    public static let maximumLifecycleRecords = 50000
    public static let maximumJobs = 50000

    public var host: String
    /// Lifecycle events exist only from here on; earlier availability is unknown.
    public internal(set) var recordingSince: Date
    /// Sorted by creation, repository and job ID, so identical inputs give identical files.
    public internal(set) var jobs: [JobRecord] = []
    /// In the order recorded, which is time order.
    public internal(set) var lifecycle: [LifecycleRecord] = []
    /// The single contiguous period of each repository that was read completely.
    public internal(set) var coverage: [String: DateInterval] = [:]
    public internal(set) var lastImport: ImportSummary?

    public init(host: String, recordingSince: Date) {
        self.host = host
        self.recordingSince = recordingSince
    }

    public mutating func record(_ record: LifecycleRecord) {
        lifecycle.append(record)
        if lifecycle.count > Self.maximumLifecycleRecords {
            lifecycle.removeFirst(lifecycle.count - Self.maximumLifecycleRecords)
        }
    }

    /// Replaces stored attempts that share a repository and job ID, so re-imports never duplicate.
    public mutating func upsert(_ records: [JobRecord]) {
        var byKey = Dictionary(jobs.map { (JobKey($0), $0) }, uniquingKeysWith: { _, new in new })
        for record in records {
            byKey[JobKey(record)] = record
        }
        jobs = byKey.values.sorted(by: JobKey.order)
        if jobs.count > Self.maximumJobs {
            jobs.removeFirst(jobs.count - Self.maximumJobs)
        }
    }

    public mutating func apply(_ result: JobImport) {
        upsert(result.jobs)
        for (repository, interval) in result.covered {
            if let existing = coverage[repository], interval.start <= existing.end {
                coverage[repository] = DateInterval(start: min(existing.start, interval.start), end: max(existing.end, interval.end))
            } else {
                coverage[repository] = interval
            }
        }
        lastImport = ImportSummary(date: result.date, outcome: result.outcome)
        expire(now: result.date)
    }

    /// Lifecycle events recorded before this ledger was loaded, merged in time order.
    public func merging(lifecycleOf other: JobHistoryLedger) -> JobHistoryLedger {
        var merged = self
        for record in other.lifecycle {
            merged.record(record)
        }
        merged.lifecycle.sort { $0.date < $1.date }
        return merged
    }

    /// Drops detail older than the window. Keeps jobs still running across the boundary and the
    /// last lifecycle event of each pool and slot before it, so the state at the window start is known.
    public mutating func expire(now: Date) {
        let cutoff = now.addingTimeInterval(-Self.window)
        jobs.removeAll { job in
            if let completedAt = job.completedAt {
                return completedAt < cutoff
            }
            return job.createdAt < cutoff.addingTimeInterval(-Self.window)
        }
        var initialState: [String: Int] = [:]
        for (index, record) in lifecycle.enumerated() where record.date < cutoff {
            initialState["\(record.pool.rawValue)#\(record.event.slot ?? "")"] = index
        }
        let kept = Set(initialState.values)
        lifecycle = lifecycle.enumerated().filter { $0.element.date >= cutoff || kept.contains($0.offset) }.map(\.element)
        coverage = coverage.compactMapValues { interval in
            guard interval.end >= cutoff else {
                return nil
            }
            return DateInterval(start: max(interval.start, cutoff), end: interval.end)
        }
        recordingSince = max(recordingSince, cutoff)
    }

    /// Where the next import of a repository starts: a day before its coverage ends, so re-runs of
    /// recent runs are seen, and no later than its oldest unfinished job.
    func importStart(for repository: String, now: Date) -> Date {
        let windowStart = now.addingTimeInterval(-Self.window)
        guard let covered = coverage[repository] else {
            return windowStart
        }
        let unfinished = jobs.filter { $0.repository == repository && $0.status != .completed }.map(\.createdAt)
        let start = ([covered.end.addingTimeInterval(-JobHistoryImporter.rereadOverlap)] + unfinished).min() ?? windowStart
        return max(start, windowStart)
    }
}

private struct JobKey: Hashable {
    let repository: String
    let jobID: Int

    init(_ record: JobRecord) {
        repository = record.repository
        jobID = record.jobID
    }

    static func order(_ lhs: JobRecord, _ rhs: JobRecord) -> Bool {
        (lhs.createdAt, lhs.repository, lhs.jobID) < (rhs.createdAt, rhs.repository, rhs.jobID)
    }
}
