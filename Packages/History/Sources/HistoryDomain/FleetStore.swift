import Foundation

public protocol FleetStore: Sendable {
    func load() async throws -> FleetLedger?
    /// What is saved, without changing the file: nothing expires, nothing is written, and an unreadable file stays put.
    func read() async throws -> FleetLedger?
    func save(_ ledger: FleetLedger) async throws
}

public extension FleetStore {
    func read() async throws -> FleetLedger? {
        try await load()
    }
}

/// Snapshots imported from this Mac and every configured host. Jobs are unique by repository and job ID.
public struct FleetLedger: Codable, Equatable, Sendable {
    /// The name this Mac's own snapshot is stored under, so no listed Mac may use it.
    public static let thisMac = "local"

    public var hosts: [String: StoredHostSnapshot]

    public init(hosts: [String: StoredHostSnapshot] = [:]) {
        self.hosts = hosts
    }

    public mutating func importSnapshot(_ snapshot: AnalyticsSnapshot, named name: String, reachable: Bool, now: Date) {
        hosts[name] = StoredHostSnapshot(
            name: name,
            snapshot: snapshot,
            lastSnapshotAt: snapshot.exportedAt,
            reachable: reachable,
            importedAt: now
        )
    }

    /// Forgets every host not named, with its jobs and hours.
    public mutating func retainHosts(named names: Set<String>) {
        hosts = hosts.filter { names.contains($0.key) }
    }

    public mutating func markUnreachable(_ name: String) {
        if var stored = hosts[name] {
            stored.reachable = false
            stored.nonLocal = false
            hosts[name] = stored
        } else {
            hosts[name] = StoredHostSnapshot(name: name, snapshot: nil, lastSnapshotAt: nil, reachable: false, importedAt: nil)
        }
    }

    public mutating func markNonLocal(_ name: String) {
        hosts[name] = StoredHostSnapshot(
            name: name, snapshot: hosts[name]?.snapshot, lastSnapshotAt: hosts[name]?.lastSnapshotAt,
            reachable: false, importedAt: hosts[name]?.importedAt, nonLocal: true
        )
    }

    /// Combined jobs, one per repository and job ID. The copy that ran on its host wins.
    public func mergedJobs() -> [SnapshotJob] {
        var chosen: [JobMatch: SnapshotJob] = [:]
        for stored in hosts.values {
            for job in stored.snapshot?.jobs ?? [] {
                if let existing = chosen[job.identity] {
                    chosen[job.identity] = Self.preferred(existing, job)
                } else {
                    chosen[job.identity] = job
                }
            }
        }
        return chosen.values.sorted { left, right in
            (left.createdAt, left.repository, left.jobID) < (right.createdAt, right.repository, right.jobID)
        }
    }

    /// Combined hourly readings, one per Mac and hour. A Mac that two snapshots describe counts once, from the fuller one.
    public func hostHours() -> [SnapshotHostHour] {
        struct Slot: Hashable {
            var host: String
            var hourStart: Date
        }
        var chosen: [Slot: SnapshotHostHour] = [:]
        for stored in hosts.values.sorted(by: { $0.name < $1.name }) {
            for hour in stored.snapshot?.hostHours ?? [] {
                let slot = Slot(host: stored.snapshot?.hostID ?? hour.host, hourStart: hour.hourStart)
                if let existing = chosen[slot], existing.sampleCount >= hour.sampleCount {
                    continue
                }
                chosen[slot] = hour
            }
        }
        return chosen.values.sorted { ($0.host, $0.hourStart) < ($1.host, $1.hourStart) }
    }

    fileprivate static func preferred(_ lhs: SnapshotJob, _ rhs: SnapshotJob) -> SnapshotJob {
        if lhs.ranHere != rhs.ranHere {
            return lhs.ranHere ? lhs : rhs
        }
        let left = completeness(lhs)
        let right = completeness(rhs)
        if left != right {
            return left > right ? lhs : rhs
        }
        return lhs.host <= rhs.host ? lhs : rhs
    }

    fileprivate static func completeness(_ job: SnapshotJob) -> Int {
        (job.startedAt == nil ? 0 : 1) + (job.completedAt == nil ? 0 : 1) + (job.cpuPercents.isEmpty ? 0 : 1)
    }
}

public struct StoredHostSnapshot: Codable, Equatable, Sendable {
    public var name: String
    public var snapshot: AnalyticsSnapshot?
    public var lastSnapshotAt: Date?
    public var reachable: Bool
    public var importedAt: Date?
    public var nonLocal: Bool

    public init(
        name: String,
        snapshot: AnalyticsSnapshot?,
        lastSnapshotAt: Date?,
        reachable: Bool,
        importedAt: Date?,
        nonLocal: Bool = false
    ) {
        self.name = name
        self.snapshot = snapshot
        self.lastSnapshotAt = lastSnapshotAt
        self.reachable = reachable
        self.importedAt = importedAt
        self.nonLocal = nonLocal
    }
}

/// In-memory fleet store for tests and for a process that has not opened a file yet.
public final class MemoryFleetStore: FleetStore, @unchecked Sendable {
    public var ledger: FleetLedger?

    public init(ledger: FleetLedger? = nil) {
        self.ledger = ledger
    }

    public func load() async throws -> FleetLedger? { ledger }

    public func save(_ ledger: FleetLedger) async throws {
        self.ledger = ledger
    }
}

/// Cross-host percentiles, totals and groups `analytics fleet` reports.
public enum FleetAnalytics {
    public static let groupKeys = ["repo", "workflow", "job-name", "runner-label", "host", "hour"]

    public struct Report: Equatable, Sendable {
        public var partial: Bool
        public var staleAfterSeconds: Double
        public var groupBy: [String]
        public var hosts: [HostStatus]
        public var totals: Totals
        public var groups: [Group]
    }

    public struct HostStatus: Equatable, Sendable {
        public var name: String
        public var host: String?
        public var status: String
        public var lastSnapshotAt: Date?
        public var coverage: SnapshotCoverage?
    }

    public struct Totals: Equatable, Sendable {
        public var jobCount: Int
        public var queueWait: TelemetryAnalytics.Percentiles
        public var duration: TelemetryAnalytics.Percentiles
        public var utilization: TelemetryAnalytics.Percentiles
        public var idleSeconds: Double?
        public var cpu: TelemetryAnalytics.Percentiles
        public var peakMemoryBytes: UInt64?
    }

    public struct Group: Equatable, Sendable {
        public var repo: String?
        public var workflow: String?
        public var jobName: String?
        public var runnerLabel: String?
        public var host: String?
        public var hour: Int?
        public var jobCount: Int
        public var demand: Int
        public var queueWait: TelemetryAnalytics.Percentiles
        public var duration: TelemetryAnalytics.Percentiles
        public var utilization: TelemetryAnalytics.Percentiles
        public var idleSeconds: Double?
    }

    public static func parseGroupBy(_ raw: String?) throws -> [String] {
        guard let raw, !raw.isEmpty else {
            return []
        }
        let keys = raw.split(separator: ",", omittingEmptySubsequences: false).map { key in
            key.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard keys.allSatisfy({ groupKeys.contains($0) }), Set(keys).count == keys.count, !keys.contains("") else {
            throw FleetGroupError.invalid
        }
        return keys
    }

    public static func report(
        ledger: FleetLedger,
        groupBy: [String],
        now: Date,
        staleAfter: TimeInterval = FleetRetention.staleAfter
    ) -> Report {
        let jobs = ledger.mergedJobs()
        let hours = ledger.hostHours()
        let hosts = ledger.hosts.values.sorted { $0.name < $1.name }.map { stored -> HostStatus in
            HostStatus(
                name: stored.name,
                host: stored.snapshot?.host,
                status: status(of: stored, now: now, staleAfter: staleAfter),
                lastSnapshotAt: stored.lastSnapshotAt,
                coverage: stored.snapshot?.coverage
            )
        }
        let partial = hosts.contains { $0.status != "ok" }
        return Report(
            partial: partial,
            staleAfterSeconds: staleAfter,
            groupBy: groupBy,
            hosts: hosts,
            totals: totals(jobs: jobs, hours: hours),
            groups: groupBy.isEmpty ? [] : groups(jobs: jobs, hours: hours, keys: groupBy)
        )
    }

    static func status(of stored: StoredHostSnapshot, now: Date, staleAfter: TimeInterval) -> String {
        if stored.nonLocal {
            return "nonLocal"
        }
        let stale = (stored.importedAt ?? stored.lastSnapshotAt).map { now.timeIntervalSince($0) > staleAfter } ?? false
        switch (stored.reachable, stale, stored.snapshot == nil) {
        case (false, true, _):
            return "unreachableAndStale"
        case (false, false, true):
            return "unreachable"
        case (false, false, false):
            return "unreachable"
        case (true, true, _):
            return "stale"
        case (true, false, true):
            return "unreachable"
        case (true, false, false):
            return "ok"
        }
    }

    fileprivate static func totals(jobs: [SnapshotJob], hours: [SnapshotHostHour]) -> Totals {
        Totals(
            jobCount: jobs.count,
            queueWait: TelemetryAnalytics.percentiles(jobs.compactMap(\.queueWaitSeconds)),
            duration: TelemetryAnalytics.percentiles(jobs.compactMap(\.durationSeconds)),
            utilization: TelemetryAnalytics.percentiles(hours.compactMap(\.utilization)),
            idleSeconds: idle(hours),
            cpu: TelemetryAnalytics.percentiles(jobs.flatMap(\.cpuPercents)),
            peakMemoryBytes: jobs.compactMap(\.peakMemoryBytes).max()
        )
    }

    fileprivate static func groups(jobs: [SnapshotJob], hours: [SnapshotHostHour], keys: [String]) -> [Group] {
        var buckets: [GroupKey: [SnapshotJob]] = [:]
        for job in jobs {
            for key in keysFor(job, keys: keys) {
                buckets[key, default: []].append(job)
            }
        }
        if Set(keys).isSubset(of: ["host", "hour"]) {
            for row in hours {
                let key = GroupKey(host: keys.contains("host") ? row.host : nil, hour: keys.contains("hour") ? row.hour : nil)
                buckets[key] = buckets[key] ?? []
            }
        }
        return buckets.keys.sorted().map { key in
            let rows = buckets[key] ?? []
            let hourRows: [SnapshotHostHour]
            if keys.contains("hour"), let hour = key.hour {
                hourRows = hours.filter { $0.hour == hour && (key.host == nil || $0.host == key.host) }
            } else if let host = key.host {
                hourRows = hours.filter { $0.host == host }
            } else {
                hourRows = []
            }
            return Group(
                repo: key.repo,
                workflow: key.workflow,
                jobName: key.jobName,
                runnerLabel: key.runnerLabel,
                host: key.host,
                hour: key.hour,
                jobCount: rows.count,
                demand: rows.count,
                queueWait: TelemetryAnalytics.percentiles(rows.compactMap(\.queueWaitSeconds)),
                duration: TelemetryAnalytics.percentiles(rows.compactMap(\.durationSeconds)),
                utilization: TelemetryAnalytics.percentiles(hourRows.compactMap(\.utilization)),
                idleSeconds: idle(hourRows)
            )
        }
    }

    fileprivate static func keysFor(_ job: SnapshotJob, keys: [String]) -> [GroupKey] {
        let labels: [String?]
        if keys.contains("runner-label") {
            labels = job.runnerLabels.isEmpty ? [""] : job.runnerLabels
        } else {
            labels = [nil]
        }
        return labels.map { label in
            GroupKey(
                repo: keys.contains("repo") ? job.repository : nil,
                workflow: keys.contains("workflow") ? (job.workflow ?? "") : nil,
                jobName: keys.contains("job-name") ? (job.jobName ?? "") : nil,
                runnerLabel: keys.contains("runner-label") ? label : nil,
                host: keys.contains("host") ? job.host : nil,
                hour: keys.contains("hour") ? FleetCalendar.hour(of: job.createdAt) : nil
            )
        }
    }

    fileprivate static func idle(_ hours: [SnapshotHostHour]) -> Double? {
        let values = hours.compactMap(\.idleSeconds)
        guard !values.isEmpty else {
            return nil
        }
        return values.reduce(0, +)
    }
}

public enum FleetGroupError: Error {
    case invalid
}

private struct GroupKey: Hashable, Comparable {
    var repo: String?
    var workflow: String?
    var jobName: String?
    var runnerLabel: String?
    var host: String?
    var hour: Int?

    static func < (lhs: Self, rhs: Self) -> Bool {
        (lhs.repo ?? "", lhs.workflow ?? "", lhs.jobName ?? "", lhs.runnerLabel ?? "", lhs.host ?? "", lhs.hour ?? -1)
            < (rhs.repo ?? "", rhs.workflow ?? "", rhs.jobName ?? "", rhs.runnerLabel ?? "", rhs.host ?? "", rhs.hour ?? -1)
    }
}
