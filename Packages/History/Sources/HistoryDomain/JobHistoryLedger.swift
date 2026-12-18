import Foundation
import VirtualMachineDomain

/// Everything history keeps on disk: eligible job attempts, fleet lifecycle events and which
/// periods of which repositories were read completely. Bounded to a rolling 28-day window.
public struct JobHistoryLedger: Codable, Equatable, Sendable {
    public static let window: TimeInterval = 28 * 24 * 3_600
    /// Caps a runaway event source; at about four events per guest this is far more than 28 days of jobs.
    public static let maximumLifecycleRecords = 50_000
    public static let maximumJobs = 50_000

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
    /// Hourly peaks of the snapshots admission read before starts, oldest first.
    public internal(set) var resources: [ResourceHour] = []

    private enum CodingKeys: String, CodingKey {
        case host, recordingSince, jobs, lifecycle, coverage, lastImport, resources
    }

    public init(host: String, recordingSince: Date) {
        self.host = host
        self.recordingSince = recordingSince
    }

    /// Files saved before resource samples existed have no `resources` key.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        host = try container.decode(String.self, forKey: .host)
        recordingSince = try container.decode(Date.self, forKey: .recordingSince)
        jobs = try container.decode([JobRecord].self, forKey: .jobs)
        lifecycle = try container.decode([LifecycleRecord].self, forKey: .lifecycle)
        coverage = try container.decode([String: DateInterval].self, forKey: .coverage)
        lastImport = try container.decodeIfPresent(ImportSummary.self, forKey: .lastImport)
        resources = try container.decodeIfPresent([ResourceHour].self, forKey: .resources) ?? []
    }

    /// Returns whether a peak or the hour changed, so a caller can skip saving a sample that adds only a count.
    @discardableResult
    public mutating func recordResources(_ sample: ResourceSample, at date: Date) -> Bool {
        let hour = ResourceHour.start(of: date)
        if let index = resources.lastIndex(where: { $0.hour == hour }) {
            let before = resources[index]
            resources[index].add(sample, at: date)
            return !resources[index].hasSamePeaks(as: before)
        } else {
            var entry = ResourceHour(hour: hour, at: date)
            entry.add(sample, at: date)
            resources.append(entry)
            resources.sort { $0.hour < $1.hour }
            return true
        }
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
        // A complete or partial import read the repository listing: every listed repository is either covered
        // or named in a problem. Coverage of a repository it no longer lists would hold back the common period.
        let listed: Set<String>? = switch result.outcome {
        case .complete: Set(result.covered.keys)
        case let .partial(problems): Set(result.covered.keys).union(problems.map(\.repository))
        case .permissionNotGranted, .failed: nil
        }
        if let listed {
            coverage = coverage.filter { listed.contains($0.key) }
        }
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
    public func merging(lifecycleOf other: Self) -> Self {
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
        resources.removeAll { $0.last < cutoff }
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
