import ControlProtocol
import Foundation
import HistoryDomain

/// `analytics job` and `analytics host`: read-only summaries of stored samples.
@MainActor
struct AnalyticsCommands {
    let app: ControlAppInfo
    let history: JobHistory
    let telemetry: ResourceTelemetry

    func handle(_ invocation: ControlInvocation) async -> Data {
        await history.load()
        await telemetry.load()
        switch invocation.command.words {
        case ["analytics", "job"]:
            return job(invocation)
        case ["analytics", "host"]:
            return host(invocation)
        default:
            return ControlJSON.failure(.usage, code: "usage", message: "\(invocation.command.name) is not answered by this app", app: app)
        }
    }
}

private extension AnalyticsCommands {
    func job(_ invocation: ControlInvocation) -> Data {
        let raw = invocation.arguments[0]
        guard let jobID = Int(raw) else {
            return ControlJSON.failure(.usage, code: "usage", message: "analytics job needs a numeric JOB. Usage: tartelet analytics job <JOB>", app: app)
        }
        guard let record = history.job(id: jobID) else {
            return ControlJSON.failure(.usage, code: "notFound", message: "No stored job has ID \(jobID).", app: app)
        }
        let samples = telemetry.samples(for: record)
        guard !samples.isEmpty else {
            return ControlJSON.failure(
                .refused, code: "noSamples",
                message: "Job \(jobID) is stored, but no resource samples were recorded for it.",
                app: app
            )
        }
        let summary = TelemetryAnalytics.job(record, samples: samples, includeSeries: invocation.switches.contains("--series"))
        return reply(JobAnalyticsProjection(summary, includeSeries: invocation.switches.contains("--series")))
    }

    func host(_ invocation: ControlInvocation) -> Data {
        let since = invocation.strings["--since"]?.first ?? "1h"
        guard let duration = TelemetryDuration.parse(since) else {
            return ControlJSON.failure(
                .usage, code: "invalidSince",
                message: "--since needs a duration such as 30s, 5m, 1h or 7d.",
                app: app
            )
        }
        let end = Date()
        let start = end.addingTimeInterval(-duration)
        let samples = telemetry.hostSamples(since: start, until: end)
        let summary = TelemetryAnalytics.host(samples: samples, host: telemetry.host, since: since)
        return reply(HostAnalyticsProjection(summary))
    }

    func reply(_ result: some Encodable) -> Data {
        ControlJSON.line(ControlReply(app: app, result: result))
    }
}

/// Encodes a missing metric as JSON null, never as zero.
struct JSONMetric<Value: Encodable>: Encodable {
    var value: Value?

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        if let value {
            try container.encode(value)
        } else {
            try container.encodeNil()
        }
    }
}

struct PercentileProjection: Encodable {
    var p50: JSONMetric<Double>
    var p90: JSONMetric<Double>
    var p95: JSONMetric<Double>
    var p99: JSONMetric<Double>

    init(_ percentiles: TelemetryAnalytics.Percentiles) {
        p50 = JSONMetric(value: percentiles.p50)
        p90 = JSONMetric(value: percentiles.p90)
        p95 = JSONMetric(value: percentiles.p95)
        p99 = JSONMetric(value: percentiles.p99)
    }
}

struct JobAnalyticsProjection: Encodable {
    struct Event: Encodable {
        var timestamp: Date
        var detail: String
    }

    struct VMSpec: Encodable {
        var vcpus: JSONMetric<Int>
        var memoryBytes: JSONMetric<UInt64>
    }

    struct Sample: Encodable {
        var timestamp: Date
        var cpuPercent: JSONMetric<Double>
        var memoryUsedBytes: JSONMetric<UInt64>
        var swapUsedBytes: JSONMetric<UInt64>
        var diskReadBytes: JSONMetric<UInt64>
        var diskWriteBytes: JSONMetric<UInt64>
        var networkRxBytes: JSONMetric<UInt64>
        var networkTxBytes: JSONMetric<UInt64>
        var outOfMemory: Bool
        var vcpus: JSONMetric<Int>
        var memoryBytes: JSONMetric<UInt64>

        init(_ sample: JobTelemetrySample) {
            timestamp = sample.date
            cpuPercent = JSONMetric(value: sample.cpuPercent)
            memoryUsedBytes = JSONMetric(value: sample.memoryUsedBytes)
            swapUsedBytes = JSONMetric(value: sample.swapUsedBytes)
            diskReadBytes = JSONMetric(value: sample.diskReadBytes)
            diskWriteBytes = JSONMetric(value: sample.diskWriteBytes)
            networkRxBytes = JSONMetric(value: sample.networkRxBytes)
            networkTxBytes = JSONMetric(value: sample.networkTxBytes)
            outOfMemory = sample.outOfMemory
            vcpus = JSONMetric(value: sample.vcpus)
            memoryBytes = JSONMetric(value: sample.memoryBytes)
        }
    }

    var jobID: Int
    var host: String
    var pool: JSONMetric<String>
    var runner: JSONMetric<String>
    var sampleCount: Int
    var coverage: JSONMetric<Double>
    var intervalSeconds: Double
    var cpu: PercentileProjection
    var peakMemoryBytes: JSONMetric<UInt64>
    var diskReadBytes: JSONMetric<UInt64>
    var diskWriteBytes: JSONMetric<UInt64>
    var networkRxBytes: JSONMetric<UInt64>
    var networkTxBytes: JSONMetric<UInt64>
    var outOfMemoryEvents: [Event]
    var vm: VMSpec
    var series: [Sample]?

    init(_ summary: TelemetryAnalytics.JobSummary, includeSeries: Bool) {
        jobID = summary.jobID
        host = summary.host
        pool = JSONMetric(value: summary.pool)
        runner = JSONMetric(value: summary.runner)
        sampleCount = summary.sampleCount
        coverage = JSONMetric(value: summary.coverage)
        intervalSeconds = summary.intervalSeconds
        cpu = PercentileProjection(summary.cpu)
        peakMemoryBytes = JSONMetric(value: summary.peakMemoryBytes)
        diskReadBytes = JSONMetric(value: summary.diskReadBytes)
        diskWriteBytes = JSONMetric(value: summary.diskWriteBytes)
        networkRxBytes = JSONMetric(value: summary.networkRxBytes)
        networkTxBytes = JSONMetric(value: summary.networkTxBytes)
        outOfMemoryEvents = summary.outOfMemoryEvents.map { Event(timestamp: $0.timestamp, detail: $0.detail) }
        vm = VMSpec(vcpus: JSONMetric(value: summary.vcpus), memoryBytes: JSONMetric(value: summary.memoryBytes))
        series = includeSeries ? summary.series.map(Sample.init) : nil
    }
}

struct HostAnalyticsProjection: Encodable {
    struct Sample: Encodable {
        var timestamp: Date
        var utilization: JSONMetric<Double>
        var idle: JSONMetric<Double>
        var queueDepth: JSONMetric<Int>
        var jobRunning: Bool

        init(_ sample: HostTelemetrySample) {
            timestamp = sample.date
            utilization = JSONMetric(value: sample.utilizationPercent)
            idle = JSONMetric(value: sample.idlePercent)
            queueDepth = JSONMetric(value: sample.queueDepth)
            jobRunning = sample.jobRunning
        }
    }

    var host: String
    var since: String
    var intervalSeconds: Double
    var retentionSeconds: Double
    var sampleCount: Int
    var utilization: PercentileProjection
    var idleSeconds: JSONMetric<Double>
    var queueDepth: PercentileProjection
    var series: [Sample]

    init(_ summary: TelemetryAnalytics.HostSummary) {
        host = summary.host
        since = summary.since
        intervalSeconds = summary.intervalSeconds
        retentionSeconds = summary.retentionSeconds
        sampleCount = summary.sampleCount
        utilization = PercentileProjection(summary.utilization)
        idleSeconds = JSONMetric(value: summary.idleSeconds)
        queueDepth = PercentileProjection(summary.queueDepth)
        series = summary.series.map(Sample.init)
    }
}
