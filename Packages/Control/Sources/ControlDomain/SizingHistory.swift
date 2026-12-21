import ControlProtocol
import Foundation
import HistoryDomain

/// What `layout size` takes from the job history and host samples `analytics snapshot` exports: per pool, how many jobs
/// finished, how long they waited and ran, how fast they arrived at the busiest hours and how large they were; for the host,
/// how idle it was and at which hours it was busy.
enum SizingHistory {
    static let busiestHourLimit = 6

    static func make(_ snapshot: AnalyticsSnapshot, now: Date) -> VMSizing.History? {
        let jobs = snapshot.jobs.filter(\.ranHere)
        guard !jobs.isEmpty else {
            return nil
        }
        let earliest = snapshot.coverage.from ?? jobs.map(\.createdAt).min() ?? now
        let days = max((snapshot.coverage.to ?? now).timeIntervalSince(earliest) / 86_400, 1.0 / 24)
        var pools: [VMLayout.System: VMSizing.PoolHistory] = [:]
        for (name, system) in [("macOS", VMLayout.System.mac), ("linux", .lnx)] {
            let rows = jobs.filter { $0.pool == name }
            if !rows.isEmpty {
                pools[system] = poolHistory(rows)
            }
        }
        let hours = snapshot.hostHours
        let utilization = hours.compactMap(\.utilization)
        let sampled = hours.reduce(0.0) { $0 + Double($1.sampleCount) * TelemetryRetention.interval }
        let idle = hours.reduce(0.0) { $0 + ($1.idleSeconds ?? 0) }
        return VMSizing.History(
            windowDays: days, pools: pools,
            meanUtilization: utilization.isEmpty ? nil : utilization.reduce(0, +) / Double(utilization.count),
            idleShare: sampled > 0 ? min(1, idle / sampled) : nil,
            busiestHoursUTC: busiestHours(jobs)
        )
    }

    private static func poolHistory(_ rows: [SnapshotJob]) -> VMSizing.PoolHistory {
        let finished = rows.filter { $0.completedAt != nil }
        let durations = finished.compactMap(\.durationSeconds)
        let sized = finished.last { $0.vcpus != nil && $0.memoryBytes != nil }
        return VMSizing.PoolHistory(
            jobs: finished.count,
            queueWaitP90Seconds: percentile90(finished.compactMap(\.queueWaitSeconds)),
            meanDurationSeconds: durations.isEmpty ? nil : durations.reduce(0, +) / Double(durations.count),
            peakArrivalsPerHour: percentile90(arrivalsPerActiveHour(finished)),
            peakMemoryP90Bytes: percentile90(finished.compactMap { $0.peakMemoryBytes.map { Double($0) } }).map { UInt64($0) },
            cpuP90Percent: percentile90(finished.compactMap(\.cpu.p90)),
            jobSize: sized.flatMap { job in
                job.vcpus.flatMap { vcpus in job.memoryBytes.map { VMSizing.Size(vcpus: vcpus, memoryBytes: $0) } }
            }
        )
    }

    /// Jobs queued in each hour that had any (a saturated pool caps starts at its service rate, so starts understate arrivals), so quiet nights do not water down the busy hours.
    private static func arrivalsPerActiveHour(_ jobs: [SnapshotJob]) -> [Double] {
        var counts: [Int: Int] = [:]
        for job in jobs {
            counts[Int(job.createdAt.timeIntervalSince1970 / 3_600), default: 0] += 1
        }
        return counts.values.map(Double.init)
    }

    /// The UTC hours of day whose job arrivals reach three quarters of the busiest hour's, at most six of them.
    private static func busiestHours(_ jobs: [SnapshotJob]) -> [Int] {
        var byHour: [Int: Int] = [:]
        for job in jobs {
            byHour[Int(job.createdAt.timeIntervalSince1970 / 3_600) % 24, default: 0] += 1
        }
        guard let top = byHour.values.max() else {
            return []
        }
        let busy = byHour.filter { $0.value * 4 >= top * 3 }.sorted { ($1.value, $0.key) < ($0.value, $1.key) }
        return Array(busy.prefix(busiestHourLimit).map(\.key)).sorted()
    }

    /// Nearest-rank 90th percentile.
    static func percentile90(_ values: [Double]) -> Double? {
        guard !values.isEmpty else {
            return nil
        }
        let sorted = values.sorted()
        return sorted[max(0, Int((Double(sorted.count) * 0.9).rounded(.up)) - 1)]
    }
}
