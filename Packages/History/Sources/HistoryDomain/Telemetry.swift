import Foundation
import VirtualMachineDomain

/// How often Tartelet samples host and runner-VM resources, and how long those samples are kept.
public enum TelemetryRetention {
    /// Documented sample interval. Sampling runs on its own task and never waits on a runner start.
    public static let interval: TimeInterval = 5
    /// Samples older than this are dropped. Matches the job-history window.
    public static let window: TimeInterval = JobHistoryLedger.window
    /// Caps a runaway sampler; 28 days at the documented interval is well under this.
    public static let maximumHostSamples = 500_000
    public static let maximumJobSamples = 500_000
}

/// One continuous reading of a runner VM while its job executes. Missing metrics stay nil, never zero.
public struct JobTelemetrySample: Codable, Equatable, Sendable {
    public var date: Date
    public var host: String
    public var pool: RunnerPool
    public var runner: String
    public var jobID: Int?
    public var cpuPercent: Double?
    public var memoryUsedBytes: UInt64?
    public var swapUsedBytes: UInt64?
    public var diskReadBytes: UInt64?
    public var diskWriteBytes: UInt64?
    public var networkRxBytes: UInt64?
    public var networkTxBytes: UInt64?
    public var outOfMemory: Bool
    public var vcpus: Int?
    public var memoryBytes: UInt64?

    public init(
        date: Date,
        host: String,
        pool: RunnerPool,
        runner: String,
        jobID: Int? = nil,
        cpuPercent: Double? = nil,
        memoryUsedBytes: UInt64? = nil,
        swapUsedBytes: UInt64? = nil,
        diskReadBytes: UInt64? = nil,
        diskWriteBytes: UInt64? = nil,
        networkRxBytes: UInt64? = nil,
        networkTxBytes: UInt64? = nil,
        outOfMemory: Bool = false,
        vcpus: Int? = nil,
        memoryBytes: UInt64? = nil
    ) {
        self.date = date
        self.host = host
        self.pool = pool
        self.runner = runner
        self.jobID = jobID
        self.cpuPercent = cpuPercent
        self.memoryUsedBytes = memoryUsedBytes
        self.swapUsedBytes = swapUsedBytes
        self.diskReadBytes = diskReadBytes
        self.diskWriteBytes = diskWriteBytes
        self.networkRxBytes = networkRxBytes
        self.networkTxBytes = networkTxBytes
        self.outOfMemory = outOfMemory
        self.vcpus = vcpus
        self.memoryBytes = memoryBytes
    }
}

/// One host reading, taken whether or not a job is running.
public struct HostTelemetrySample: Codable, Equatable, Sendable {
    public var date: Date
    public var host: String
    public var utilizationPercent: Double?
    public var idlePercent: Double?
    public var queueDepth: Int?
    public var jobRunning: Bool
    public var cpuPercent: Double?
    public var memoryUsedBytes: UInt64?
    public var swapUsedBytes: UInt64?
    public var diskReadBytes: UInt64?
    public var diskWriteBytes: UInt64?
    public var networkRxBytes: UInt64?
    public var networkTxBytes: UInt64?
    public var outOfMemory: Bool

    public init(
        date: Date,
        host: String,
        utilizationPercent: Double? = nil,
        idlePercent: Double? = nil,
        queueDepth: Int? = nil,
        jobRunning: Bool = false,
        cpuPercent: Double? = nil,
        memoryUsedBytes: UInt64? = nil,
        swapUsedBytes: UInt64? = nil,
        diskReadBytes: UInt64? = nil,
        diskWriteBytes: UInt64? = nil,
        networkRxBytes: UInt64? = nil,
        networkTxBytes: UInt64? = nil,
        outOfMemory: Bool = false
    ) {
        self.date = date
        self.host = host
        self.utilizationPercent = utilizationPercent
        self.idlePercent = idlePercent
        self.queueDepth = queueDepth
        self.jobRunning = jobRunning
        self.cpuPercent = cpuPercent
        self.memoryUsedBytes = memoryUsedBytes
        self.swapUsedBytes = swapUsedBytes
        self.diskReadBytes = diskReadBytes
        self.diskWriteBytes = diskWriteBytes
        self.networkRxBytes = networkRxBytes
        self.networkTxBytes = networkTxBytes
        self.outOfMemory = outOfMemory
    }
}

/// Samples kept beside job history. Bounded by `TelemetryRetention`.
public struct TelemetryLedger: Codable, Equatable, Sendable {
    public var host: String
    public internal(set) var hostSamples: [HostTelemetrySample] = []
    public internal(set) var jobSamples: [JobTelemetrySample] = []

    public init(host: String) {
        self.host = host
    }

    public mutating func record(_ sample: HostTelemetrySample) {
        hostSamples.append(sample)
        trim()
    }

    public mutating func record(_ sample: JobTelemetrySample) {
        jobSamples.append(sample)
        trim()
    }

    public mutating func expire(now: Date) {
        let cutoff = now.addingTimeInterval(-TelemetryRetention.window)
        hostSamples.removeAll { $0.date < cutoff }
        jobSamples.removeAll { $0.date < cutoff }
        trim()
    }

    /// Fills in job IDs on samples whose runner and time match an imported attempt.
    public mutating func relink(jobs: [JobRecord]) {
        for index in jobSamples.indices where jobSamples[index].jobID == nil {
            if let job = Self.job(for: jobSamples[index], in: jobs) {
                jobSamples[index].jobID = job.jobID
            }
        }
    }

    public func samples(for job: JobRecord) -> [JobTelemetrySample] {
        jobSamples.filter { sample in
            if sample.jobID == job.jobID {
                return true
            }
            guard sample.jobID == nil, sample.runner == job.runnerName else {
                return false
            }
            return Self.covers(job, at: sample.date)
        }
        .sorted { $0.date < $1.date }
    }

    public func hostSamples(since start: Date, until end: Date) -> [HostTelemetrySample] {
        hostSamples.filter { $0.date >= start && $0.date <= end }.sorted { $0.date < $1.date }
    }

    static func job(for sample: JobTelemetrySample, in jobs: [JobRecord]) -> JobRecord? {
        jobs.first { job in
            job.ranHere && job.runnerName == sample.runner && covers(job, at: sample.date)
        }
    }

    static func covers(_ job: JobRecord, at date: Date) -> Bool {
        guard let started = job.startedAt else {
            return job.status == .inProgress
        }
        let end = job.completedAt ?? Date.distantFuture
        return date >= started.addingTimeInterval(-TelemetryRetention.interval)
            && date <= end.addingTimeInterval(TelemetryRetention.interval)
    }

    private mutating func trim() {
        if hostSamples.count > TelemetryRetention.maximumHostSamples {
            hostSamples.removeFirst(hostSamples.count - TelemetryRetention.maximumHostSamples)
        }
        if jobSamples.count > TelemetryRetention.maximumJobSamples {
            jobSamples.removeFirst(jobSamples.count - TelemetryRetention.maximumJobSamples)
        }
    }
}

/// Summaries `analytics job` and `analytics host` report. Missing metrics stay nil.
public enum TelemetryAnalytics {
    public struct Percentiles: Codable, Equatable, Sendable {
        public var p50: Double?
        public var p90: Double?
        public var p95: Double?
        public var p99: Double?
    }

    public struct OutOfMemoryEvent: Equatable, Sendable {
        public var timestamp: Date
        public var detail: String
    }

    public struct JobSummary: Equatable, Sendable {
        public var jobID: Int
        public var host: String
        public var pool: String?
        public var runner: String?
        public var sampleCount: Int
        public var coverage: Double?
        public var intervalSeconds: Double
        public var cpu: Percentiles
        public var peakMemoryBytes: UInt64?
        public var diskReadBytes: UInt64?
        public var diskWriteBytes: UInt64?
        public var networkRxBytes: UInt64?
        public var networkTxBytes: UInt64?
        public var outOfMemoryEvents: [OutOfMemoryEvent]
        public var vcpus: Int?
        public var memoryBytes: UInt64?
        public var series: [JobTelemetrySample]
    }

    public struct HostSummary: Equatable, Sendable {
        public var host: String
        public var since: String
        public var intervalSeconds: Double
        public var retentionSeconds: Double
        public var sampleCount: Int
        public var utilization: Percentiles
        public var idleSeconds: Double?
        public var queueDepth: Percentiles
        public var series: [HostTelemetrySample]
    }

    public static func job(
        _ job: JobRecord, samples: [JobTelemetrySample], includeSeries: Bool, interval: TimeInterval = TelemetryRetention.interval
    ) -> JobSummary {
        let cpu = percentiles(samples.compactMap(\.cpuPercent))
        return JobSummary(
            jobID: job.jobID,
            host: samples.first?.host ?? "",
            pool: job.pool?.rawValue ?? samples.first?.pool.rawValue,
            runner: job.runnerName ?? samples.first?.runner,
            sampleCount: samples.count,
            coverage: coverage(of: samples, job: job, interval: interval),
            intervalSeconds: interval,
            cpu: cpu,
            peakMemoryBytes: samples.compactMap(\.memoryUsedBytes).max(),
            diskReadBytes: total(samples.map(\.diskReadBytes)),
            diskWriteBytes: total(samples.map(\.diskWriteBytes)),
            networkRxBytes: total(samples.map(\.networkRxBytes)),
            networkTxBytes: total(samples.map(\.networkTxBytes)),
            outOfMemoryEvents: samples.filter(\.outOfMemory).map { sample in
                OutOfMemoryEvent(timestamp: sample.date, detail: "out of memory")
            },
            vcpus: samples.compactMap(\.vcpus).last,
            memoryBytes: samples.compactMap(\.memoryBytes).last,
            series: includeSeries ? samples : []
        )
    }

    public static func host(
        samples: [HostTelemetrySample],
        host: String,
        since: String,
        interval: TimeInterval = TelemetryRetention.interval
    ) -> HostSummary {
        let idleSeconds: Double?
        if samples.isEmpty {
            idleSeconds = nil
        } else {
            idleSeconds = Double(samples.filter { !$0.jobRunning }.count) * interval
        }
        return HostSummary(
            host: host,
            since: since,
            intervalSeconds: interval,
            retentionSeconds: TelemetryRetention.window,
            sampleCount: samples.count,
            utilization: percentiles(samples.compactMap(\.utilizationPercent)),
            idleSeconds: idleSeconds,
            queueDepth: percentiles(samples.compactMap(\.queueDepth).map(Double.init)),
            series: samples
        )
    }

    /// The smallest value with at least `quantile` of the sample at or below it.
    public static func nearestRank(_ quantile: Double, of sorted: [Double]) -> Double? {
        guard !sorted.isEmpty else {
            return nil
        }
        let rank = Int((quantile * Double(sorted.count)).rounded(.up))
        return sorted[min(max(rank, 1), sorted.count) - 1]
    }

    public static func percentiles(_ values: [Double]) -> Percentiles {
        let sorted = values.sorted()
        return Percentiles(
            p50: nearestRank(0.5, of: sorted),
            p90: nearestRank(0.9, of: sorted),
            p95: nearestRank(0.95, of: sorted),
            p99: nearestRank(0.99, of: sorted)
        )
    }

    /// Nil when every sample left the counter unread, so a missing total is not reported as zero.
    public static func total(_ values: [UInt64?]) -> UInt64? {
        let known = values.compactMap { $0 }
        guard !known.isEmpty else {
            return nil
        }
        return known.reduce(0, +)
    }

    static func coverage(of samples: [JobTelemetrySample], job: JobRecord, interval: TimeInterval) -> Double? {
        guard !samples.isEmpty else {
            return nil
        }
        guard let started = job.startedAt else {
            return 1
        }
        let end = job.completedAt ?? samples.last?.date ?? started
        let duration = max(end.timeIntervalSince(started), interval)
        let expected = max(duration / interval, 1)
        return min(1, Double(samples.count) / expected)
    }
}

/// Parses `30s`, `5m`, `1h` and `7d`. Any other spelling is rejected.
public enum TelemetryDuration {
    public static func parse(_ text: String) -> TimeInterval? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let unit = trimmed.last, let value = Double(trimmed.dropLast()), value > 0, value.isFinite else {
            return nil
        }
        switch unit {
        case "s":
            return value
        case "m":
            return value * 60
        case "h":
            return value * 3_600
        case "d":
            return value * 86_400
        default:
            return nil
        }
    }
}
