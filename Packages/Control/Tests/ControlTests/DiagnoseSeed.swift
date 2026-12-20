import Foundation
import HistoryData
import HistoryDomain
import VirtualMachineDomain

/// Realistic stores for `analytics diagnose`, written to a temporary folder the way the app writes them: the fleet store
/// an earlier `analytics fleet` saved, job history from `history import`, and hook reports. Every date lies one to five
/// days before today's UTC midnight, so the seed is in the past and inside the window whenever the suite runs.
enum DiagnoseSeed {
    static let gib: UInt64 = 1 << 30
    static let app = "example-org/app"

    static var midnight: Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .current
        return calendar.startOfDay(for: Date())
    }

    static func at(day: Int, hour: Int, minute: Int = 0) -> Date {
        midnight.addingTimeInterval(Double(-day * 86_400 + hour * 3_600 + minute * 60))
    }

    struct Job {
        var id: Int
        var repository = app
        var workflow: String
        var name: String?
        var pool: RunnerPool
        var created: Date
        var queue: Double
        var duration: Double = 300
        var cpu: [Double] = []
        var vcpus: Int?
        var memory: UInt64?
        var peakMemory: UInt64?
        var runID: Int?
        var tests: JobTestRecord?
        var conclusion = "success"
        /// Every sample reports critical host memory pressure.
        var pressure = false
    }

    static func record(_ job: Job, host: String = "Example Mac") -> JobRecord {
        JobRecord(
            repository: job.repository, jobID: job.id, runID: job.runID ?? job.id, runAttempt: 1, workflow: job.workflow,
            pool: job.pool, ranHere: true, status: .completed, conclusion: job.conclusion, createdAt: job.created,
            startedAt: job.created.addingTimeInterval(job.queue),
            completedAt: job.created.addingTimeInterval(job.queue + job.duration),
            runnerName: "\(job.pool.rawValue)-runner", name: job.name, labels: ["tartelet"], tests: job.tests
        )
    }

    static func snapshotJob(_ job: Job, host: String) -> SnapshotJob {
        let record = record(job, host: host)
        let start = record.startedAt ?? job.created
        let samples = job.cpu.enumerated().map { index, cpu in
            JobTelemetrySample(
                date: start.addingTimeInterval(Double(index) * 5), host: host, pool: job.pool, runner: record.runnerName ?? "",
                jobID: job.id, cpuPercent: cpu, memoryUsedBytes: job.peakMemory, outOfMemory: job.pressure, vcpus: job.vcpus,
                memoryBytes: job.memory
            )
        }
        return SnapshotJob(record, samples: samples, host: host)
    }

    static func hours(host: String, busy: [Int: Double], days: ClosedRange<Int> = 1 ... 5) -> [SnapshotHostHour] {
        days.flatMap { day in
            busy.keys.sorted().map { hour in
                SnapshotHostHour(
                    host: host, hourStart: at(day: day, hour: hour), hour: hour, utilization: busy[hour],
                    idleSeconds: 3_600 * (1 - (busy[hour] ?? 0) / 100), sampleCount: 720
                )
            }
        }
    }

    static func stored(
        _ name: String, host: String, jobs: [SnapshotJob], hours: [SnapshotHostHour], pools: [SnapshotPool]?, importedAt: Date,
        hostID: String? = nil
    ) -> StoredHostSnapshot {
        let snapshot = AnalyticsSnapshot(
            host: host, hostID: hostID ?? "host-\(name)", exportedAt: importedAt,
            coverage: SnapshotCoverage(from: jobs.first?.createdAt, to: jobs.last?.completedAt, jobCount: jobs.count, hostSampleCount: 0),
            jobs: jobs, hostHours: hours, pools: pools
        )
        return StoredHostSnapshot(name: name, snapshot: snapshot, lastSnapshotAt: importedAt, reachable: true, importedAt: importedAt)
    }

    static func pools(macOS: Int, linux: Int) -> [SnapshotPool] {
        [
            SnapshotPool(pool: "macOS", count: macOS, maximum: 2, template: macOS > 0 ? "macos-runner" : nil),
            SnapshotPool(pool: "linux", count: linux, maximum: 4, template: "ubuntu-runner")
        ]
    }

    // MARK: Writing stores

    static func write(_ folder: URL, fleet: FleetLedger?, jobs: [JobRecord], cache: [CacheHookRecord], selective: [SelectiveHookRecord] = []) async throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        if let fleet {
            try await FileFleetStore(fileURL: folder.appending(path: "fleet.json")).save(fleet)
        }
        if !jobs.isEmpty {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            let empty = JobHistoryLedger(host: "Example Mac", recordingSince: at(day: 6, hour: 0))
            var ledger = try XCTJSON.object(encoder.encode(empty))
            ledger["jobs"] = try JSONSerialization.jsonObject(with: encoder.encode(jobs))
            try JSONSerialization.data(withJSONObject: ledger, options: [.sortedKeys]).write(to: folder.appending(path: "job-history.json"))
        }
        if !cache.isEmpty || !selective.isEmpty {
            try await FileHookStore(fileURL: folder.appending(path: "hooks.json")).save(HookTelemetryLedger(cache: cache, selective: selective))
        }
    }

    static func cache(_ id: Int, key: String, result: CacheHookResult, restore: Double, day: Int) -> CacheHookRecord {
        CacheHookRecord(
            recordedAt: at(day: day, hour: 9, minute: id % 60), repository: app, jobID: id, step: 2, stepName: "Restore cache",
            template: nil, key: key, result: result, sizeBytes: 500_000_000, restoreSeconds: restore, saveSeconds: 20, persistent: false
        )
    }
}

enum XCTJSON {
    static func object(_ data: Data) throws -> [String: Any] {
        try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
    }
}
