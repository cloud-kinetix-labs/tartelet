import Foundation

/// Continuous per-job and host resource telemetry.
public extension ControlCommands {
    enum AnalyticsErrors {
        public static let notFound = ControlErrorCode(
            "notFound", .usage, "No stored job has that ID."
        )
        public static let noSamples = ControlErrorCode(
            "noSamples", .refused, "The job is stored, but no resource samples were recorded for it."
        )
        public static let invalidSince = ControlErrorCode(
            "invalidSince", .usage, "`--since` is not a duration such as 30s, 5m, 1h or 7d."
        )
    }

    /// How often samples are taken, in seconds. Documented on both analytics commands.
    static let telemetryIntervalSeconds = 5
    /// How long samples are kept, in days.
    static let telemetryRetentionDays = 28

    internal static let analytics: [ControlCommand] = [
        ControlCommand(
            ["analytics", "job"],
            arguments: ["JOB"],
            flags: [
                ControlFlag.bool("--series", summary: "Include the time series of samples.")
            ],
            summary: "Resource summary for one stored job.",
            details: "Reads samples taken every \(telemetryIntervalSeconds) seconds while the job's runner VM executed. "
                + "Reports p50/p90/p95/p99 CPU, peak memory, disk and network I/O totals, out-of-memory events, the VM spec, "
                + "sample count and coverage. `--series` adds the time series. Missing metrics are null, never zero. "
                + "Samples are kept for \(telemetryRetentionDays) days beside job history. Changes nothing.",
            result: "{jobID, host, pool?, runner?, sampleCount, coverage?, intervalSeconds, cpu:{p50?,p90?,p95?,p99?}, "
                + "peakMemoryBytes?, diskReadBytes?, diskWriteBytes?, networkRxBytes?, networkTxBytes?, "
                + "outOfMemoryEvents:[{timestamp, detail}], vm:{vcpus?, memoryBytes?}, series?}",
            errors: [AnalyticsErrors.notFound, AnalyticsErrors.noSamples]
        ),
        ControlCommand(
            ["analytics", "host"],
            flags: [
                ControlFlag(
                    "--since", value: "DURATION",
                    summary: "Window to summarise, as 30s, 5m, 1h or 7d. Defaults to 1h.",
                    kind: .string
                )
            ],
            summary: "Host utilization, idle time and queue depth over a window.",
            details: "Reads host samples taken every \(telemetryIntervalSeconds) seconds, including periods with no job running. "
                + "Returns utilization, idle time and queue depth summaries and the series for the window. "
                + "`--since` defaults to 1h. A bad duration exits 2. Samples are kept for \(telemetryRetentionDays) days. Changes nothing.",
            result: "{host, since, intervalSeconds, retentionSeconds, sampleCount, utilization:{p50?,p90?,p95?,p99?}, "
                + "idleSeconds?, queueDepth:{p50?,p90?,p95?,p99?}, series:[{timestamp, utilization?, idle?, queueDepth?, jobRunning}]}",
            errors: [AnalyticsErrors.invalidSince]
        )
    ]
}
