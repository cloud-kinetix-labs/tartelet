import Foundation
import VirtualMachineDomain

/// How long a stored host snapshot may sit before fleet analytics marks that host stale.
public enum FleetRetention {
    public static let staleAfter: TimeInterval = 3_600
    public static let snapshotSchema = 1
}

/// One host's analytics snapshot: jobs that ran here, hourly host readings, and coverage. No secrets.
public struct AnalyticsSnapshot: Codable, Equatable, Sendable {
    public var schema: Int
    public var host: String
    /// Stable identity of this Mac, so two Macs that share a localized name stay distinct.
    public var hostID: String?
    public var exportedAt: Date
    public var coverage: SnapshotCoverage
    public var jobs: [SnapshotJob]
    public var hostHours: [SnapshotHostHour]
    /// Runner pool sizes when the snapshot was taken. Nil in snapshots from a version that did not export them.
    public var pools: [SnapshotPool]?

    public init(
        schema: Int = FleetRetention.snapshotSchema,
        host: String,
        hostID: String? = nil,
        exportedAt: Date,
        coverage: SnapshotCoverage,
        jobs: [SnapshotJob],
        hostHours: [SnapshotHostHour],
        pools: [SnapshotPool]? = nil
    ) {
        self.schema = schema
        self.host = host
        self.hostID = hostID
        self.exportedAt = exportedAt
        self.coverage = coverage
        self.jobs = jobs
        self.hostHours = hostHours
        self.pools = pools
    }

    /// Builds a snapshot from this host's job history and telemetry. Jobs that ran elsewhere are left out.
    public static func make(
        host: String,
        hostID: String,
        jobs: [JobRecord],
        telemetry: TelemetryLedger,
        exportedAt: Date,
        pools: [SnapshotPool] = []
    ) -> Self {
        let ranHere = jobs.filter(\.ranHere).sorted { left, right in
            (left.createdAt, left.repository, left.jobID) < (right.createdAt, right.repository, right.jobID)
        }
        let snapshotJobs = ranHere.map { SnapshotJob($0, samples: telemetry.samples(for: $0), host: host) }
        let hours = SnapshotHostHour.buckets(telemetry.hostSamples, host: host)
        let dates = snapshotJobs.flatMap { job in
            [job.createdAt, job.startedAt, job.completedAt].compactMap { date in date }
        } + telemetry.hostSamples.map(\.date)
        return Self(
            host: host,
            hostID: hostID,
            exportedAt: exportedAt,
            coverage: SnapshotCoverage(
                from: dates.min(),
                to: dates.max(),
                jobCount: snapshotJobs.count,
                hostSampleCount: telemetry.hostSamples.count
            ),
            jobs: snapshotJobs,
            hostHours: hours,
            pools: pools
        )
    }
}

/// One runner pool's configured size, the most VMs it may run on that Mac, and its template.
public struct SnapshotPool: Codable, Equatable, Sendable {
    public var pool: String
    public var count: Int
    public var maximum: Int?
    public var template: String?

    public init(pool: String, count: Int, maximum: Int?, template: String?) {
        self.pool = pool
        self.count = count
        self.maximum = maximum
        self.template = template
    }

    /// True when the pool has a template and room for one more VM. An unknown maximum is not room.
    var canGrow: Bool {
        guard let maximum, !(template ?? "").isEmpty else {
            return false
        }
        return count < maximum
    }
}

public struct SnapshotCoverage: Codable, Equatable, Sendable {
    public var from: Date?
    public var to: Date?
    public var jobCount: Int
    public var hostSampleCount: Int

    public init(from: Date?, to: Date?, jobCount: Int, hostSampleCount: Int) {
        self.from = from
        self.to = to
        self.jobCount = jobCount
        self.hostSampleCount = hostSampleCount
    }
}

/// One job attempt as a snapshot carries it. Identity across hosts is repository and job ID.
public struct SnapshotJob: Codable, Equatable, Sendable {
    public var host: String
    public var repository: String
    public var jobID: Int
    public var workflow: String?
    public var jobName: String?
    public var runnerLabels: [String]
    public var runnerName: String?
    public var pool: String?
    public var ranHere: Bool
    public var createdAt: Date
    public var startedAt: Date?
    public var completedAt: Date?
    public var queueWaitSeconds: Double?
    public var durationSeconds: Double?
    public var cpu: TelemetryAnalytics.Percentiles
    public var cpuPercents: [Double]

    private enum CodingKeys: String, CodingKey {
        case host, repository, jobID, workflow, jobName, runnerLabels, runnerName, pool, ranHere
        case createdAt, startedAt, completedAt, queueWaitSeconds, durationSeconds
        case cpu, cpuPercents, peakMemoryBytes, diskReadBytes, diskWriteBytes, networkRxBytes, networkTxBytes
        case vcpus, memoryBytes, memoryPressureSamples
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        host = try container.decode(String.self, forKey: .host)
        repository = try container.decode(String.self, forKey: .repository)
        jobID = try container.decode(Int.self, forKey: .jobID)
        workflow = try container.decodeIfPresent(String.self, forKey: .workflow)
        jobName = try container.decodeIfPresent(String.self, forKey: .jobName)
        runnerLabels = try container.decodeIfPresent([String].self, forKey: .runnerLabels) ?? []
        runnerName = try container.decodeIfPresent(String.self, forKey: .runnerName)
        pool = try container.decodeIfPresent(String.self, forKey: .pool)
        ranHere = try container.decodeIfPresent(Bool.self, forKey: .ranHere) ?? true
        createdAt = try container.decode(Date.self, forKey: .createdAt)
        startedAt = try container.decodeIfPresent(Date.self, forKey: .startedAt)
        completedAt = try container.decodeIfPresent(Date.self, forKey: .completedAt)
        queueWaitSeconds = try container.decodeIfPresent(Double.self, forKey: .queueWaitSeconds)
        durationSeconds = try container.decodeIfPresent(Double.self, forKey: .durationSeconds)
        cpu = try container.decode(TelemetryAnalytics.Percentiles.self, forKey: .cpu)
        cpuPercents = try container.decodeIfPresent([Double].self, forKey: .cpuPercents) ?? []
        peakMemoryBytes = try container.decodeIfPresent(UInt64.self, forKey: .peakMemoryBytes)
        diskReadBytes = try container.decodeIfPresent(UInt64.self, forKey: .diskReadBytes)
        diskWriteBytes = try container.decodeIfPresent(UInt64.self, forKey: .diskWriteBytes)
        networkRxBytes = try container.decodeIfPresent(UInt64.self, forKey: .networkRxBytes)
        networkTxBytes = try container.decodeIfPresent(UInt64.self, forKey: .networkTxBytes)
        vcpus = try container.decodeIfPresent(Int.self, forKey: .vcpus)
        memoryBytes = try container.decodeIfPresent(UInt64.self, forKey: .memoryBytes)
        memoryPressureSamples = try container.decodeIfPresent(Int.self, forKey: .memoryPressureSamples)
    }
    public var peakMemoryBytes: UInt64?
    public var diskReadBytes: UInt64?
    public var diskWriteBytes: UInt64?
    public var networkRxBytes: UInt64?
    public var networkTxBytes: UInt64?
    /// The runner VM's vCPU count and RAM while the job ran. Nil when no sample read them, or in an older snapshot.
    public var vcpus: Int?
    public var memoryBytes: UInt64?
    /// Samples taken while the job ran in which the host reported critical memory pressure. Nil without samples.
    public var memoryPressureSamples: Int?

    public init(_ job: JobRecord, samples: [JobTelemetrySample], host: String) {
        self.host = host
        repository = job.repository
        jobID = job.jobID
        workflow = job.workflow
        jobName = job.name
        runnerLabels = job.labels
        runnerName = job.runnerName
        pool = job.pool?.rawValue
        ranHere = job.ranHere
        createdAt = job.createdAt
        startedAt = job.startedAt
        completedAt = job.completedAt
        queueWaitSeconds = Self.seconds(from: job.createdAt, to: job.startedAt)
        durationSeconds = Self.seconds(from: job.startedAt, to: job.completedAt)
        cpuPercents = samples.compactMap(\.cpuPercent)
        cpu = TelemetryAnalytics.percentiles(cpuPercents)
        peakMemoryBytes = samples.compactMap(\.memoryUsedBytes).max()
        diskReadBytes = TelemetryAnalytics.total(samples.map(\.diskReadBytes))
        diskWriteBytes = TelemetryAnalytics.total(samples.map(\.diskWriteBytes))
        networkRxBytes = TelemetryAnalytics.total(samples.map(\.networkRxBytes))
        networkTxBytes = TelemetryAnalytics.total(samples.map(\.networkTxBytes))
        vcpus = samples.compactMap(\.vcpus).last
        memoryBytes = samples.compactMap(\.memoryBytes).last
        memoryPressureSamples = samples.isEmpty ? nil : samples.filter(\.outOfMemory).count
    }

    public var identity: JobMatch {
        JobMatch(repository: repository, jobID: jobID)
    }

    static func seconds(from start: Date?, to end: Date?) -> Double? {
        guard let start, let end else {
            return nil
        }
        return end.timeIntervalSince(start)
    }
}

/// UTC hour bucket of host utilization and idle time.
public struct SnapshotHostHour: Codable, Equatable, Sendable {
    public var host: String
    public var hourStart: Date
    public var hour: Int
    public var utilization: Double?
    public var idleSeconds: Double?
    public var sampleCount: Int

    public init(host: String, hourStart: Date, hour: Int, utilization: Double?, idleSeconds: Double?, sampleCount: Int) {
        self.host = host
        self.hourStart = hourStart
        self.hour = hour
        self.utilization = utilization
        self.idleSeconds = idleSeconds
        self.sampleCount = sampleCount
    }

    static func buckets(_ samples: [HostTelemetrySample], host: String) -> [Self] {
        var grouped: [Date: [HostTelemetrySample]] = [:]
        for sample in samples {
            grouped[FleetCalendar.hourStart(sample.date), default: []].append(sample)
        }
        return grouped.keys.sorted().map { start in
            let rows = grouped[start] ?? []
            let utilization = rows.compactMap(\.utilizationPercent)
            let idle = rows.isEmpty ? nil : Double(rows.filter { !$0.jobRunning }.count) * TelemetryRetention.interval
            return Self(
                host: host,
                hourStart: start,
                hour: FleetCalendar.hour(of: start),
                utilization: utilization.isEmpty ? nil : utilization.reduce(0, +) / Double(utilization.count),
                idleSeconds: idle,
                sampleCount: rows.count
            )
        }
    }
}

public struct JobMatch: Hashable, Sendable {
    public var repository: String
    public var jobID: Int

    public init(repository: String, jobID: Int) {
        self.repository = repository
        self.jobID = jobID
    }
}

enum FleetCalendar {
    static let utc: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }()

    static func hourStart(_ date: Date) -> Date {
        let parts = utc.dateComponents([.year, .month, .day, .hour], from: date)
        return utc.date(from: parts) ?? date
    }

    static func hour(of date: Date) -> Int {
        utc.component(.hour, from: date)
    }
}
