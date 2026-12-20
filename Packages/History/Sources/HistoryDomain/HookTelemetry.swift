import Foundation
import Observation

public protocol HookTelemetryStore: Sendable {
    /// Nil when nothing has been saved yet.
    func load() async throws -> HookTelemetryLedger?
    /// What is saved, without changing the file: nothing expires, nothing is written, and an unreadable file stays put.
    func read() async throws -> HookTelemetryLedger?
    func save(_ ledger: HookTelemetryLedger) async throws
}

public extension HookTelemetryStore {
    func read() async throws -> HookTelemetryLedger? {
        try await load()
    }
}

/// Cache and selective-execution hook reports kept beside job history for 28 days.
public struct HookTelemetryLedger: Codable, Equatable, Sendable {
    public static let window = JobHistoryLedger.window
    public static let maximumReports = 50_000

    public var cache: [CacheHookRecord]
    public var selective: [SelectiveHookRecord]

    public init(cache: [CacheHookRecord] = [], selective: [SelectiveHookRecord] = []) {
        self.cache = cache
        self.selective = selective
    }

    public mutating func record(_ report: CacheHookRecord) {
        record(cache: [report], selective: [])
    }

    public mutating func record(_ report: SelectiveHookRecord) {
        record(cache: [], selective: [report])
    }

    public mutating func record(cache reports: [CacheHookRecord], selective extras: [SelectiveHookRecord]) {
        cache.append(contentsOf: reports)
        selective.append(contentsOf: extras)
        cache.sort(by: Self.cacheOrder)
        selective.sort(by: Self.selectiveOrder)
        trim()
    }

    /// Returns whether any report was dropped, so a caller saves only a ledger that changed.
    @discardableResult
    public mutating func expire(now: Date) -> Bool {
        let before = (cache.count, selective.count)
        let cutoff = now.addingTimeInterval(-Self.window)
        cache.removeAll { $0.recordedAt < cutoff }
        selective.removeAll { $0.recordedAt < cutoff }
        trim()
        return (cache.count, selective.count) != before
    }

    private mutating func trim() {
        if cache.count > Self.maximumReports {
            cache.removeFirst(cache.count - Self.maximumReports)
        }
        if selective.count > Self.maximumReports {
            selective.removeFirst(selective.count - Self.maximumReports)
        }
    }

    private static func cacheOrder(_ lhs: CacheHookRecord, _ rhs: CacheHookRecord) -> Bool {
        (lhs.recordedAt, lhs.repository, lhs.jobID, lhs.key) < (rhs.recordedAt, rhs.repository, rhs.jobID, rhs.key)
    }

    private static func selectiveOrder(_ lhs: SelectiveHookRecord, _ rhs: SelectiveHookRecord) -> Bool {
        (lhs.recordedAt, lhs.repository, lhs.jobID) < (rhs.recordedAt, rhs.repository, rhs.jobID)
    }
}

/// The app's hook store. Recording never blocks a runner start and never changes a job.
@MainActor
@Observable
public final class HookTelemetry {
    private static let saveProblemPrefix = "Hook reports could not be saved"

    public private(set) var storageProblem: String?

    @ObservationIgnored private var ledger: HookTelemetryLedger
    @ObservationIgnored private var isLoaded = false
    @ObservationIgnored private var loading: Task<Void, Never>?
    @ObservationIgnored private var saving: Task<Void, Never>?
    private let store: HookTelemetryStore
    private let now: () -> Date

    public init(store: HookTelemetryStore, now: @escaping () -> Date = Date.init) {
        self.store = store
        self.now = now
        ledger = HookTelemetryLedger()
    }

    public var stored: HookTelemetryLedger {
        ledger
    }

    /// Stored reports without loading: the ledger in memory once loaded, else the saved file read without expiring,
    /// saving or moving it. The problem says why the saved file could not be read.
    public func savedReports() async -> (ledger: HookTelemetryLedger, problem: String?) {
        if isLoaded {
            return (ledger, storageProblem.flatMap { $0.hasPrefix(Self.readProblemPrefix) ? $0 : nil })
        }
        do {
            return (try await store.read() ?? HookTelemetryLedger(), nil)
        } catch {
            return (HookTelemetryLedger(), "\(Self.readProblemPrefix): \(error.localizedDescription)")
        }
    }

    private static let readProblemPrefix = "Saved hook reports could not be read"

    public func load() async {
        if let loading {
            return await loading.value
        }
        let loading = Task { await readSavedLedger() }
        self.loading = loading
        await loading.value
    }

    public func record(_ report: ParsedHookReport) {
        record([report])
    }

    public func record(_ reports: [ParsedHookReport]) {
        guard !reports.isEmpty else {
            return
        }
        var cache: [CacheHookRecord] = []
        var selective: [SelectiveHookRecord] = []
        for report in reports {
            switch report {
            case let .cache(record):
                cache.append(record)
            case let .selective(record):
                selective.append(record)
            }
        }
        ledger.record(cache: cache, selective: selective)
        persist()
    }

    public func expire() {
        if ledger.expire(now: now()) {
            persist()
        }
    }

    /// Returns once every save asked for so far has reached the store.
    public func flush() async {
        await saving?.value
    }

    /// True when the newest finished save failed, so what `record` accepted exists only in memory.
    public var lastSaveFailed: Bool {
        storageProblem?.hasPrefix(Self.saveProblemPrefix) == true
    }
}

private extension HookTelemetry {
    func readSavedLedger() async {
        do {
            if let saved = try await store.load() {
                ledger = saved
            }
            storageProblem = nil
        } catch {
            storageProblem = "\(Self.readProblemPrefix): \(error.localizedDescription)"
        }
        isLoaded = true
        expire()
    }

    func persist() {
        guard isLoaded else {
            return
        }
        let snapshot = ledger
        let previous = saving
        saving = Task { [store] in
            await previous?.value
            do {
                try await store.save(snapshot)
                await MainActor.run { self.clearSaveProblem() }
            } catch {
                let message = "\(Self.saveProblemPrefix): \(error.localizedDescription)"
                await MainActor.run { self.storageProblem = message }
            }
        }
    }

    func clearSaveProblem() {
        if lastSaveFailed {
            storageProblem = nil
        }
    }
}

/// Summaries `analytics cache` and `analytics selective` report.
public enum HookAnalytics {
    public static let lowHitRate = 0.5

    public static func cache(
        reports: [CacheHookRecord],
        jobs: [JobRecord],
        repository: String?,
        since: Date?
    ) -> CacheAnalyticsSummary {
        let filtered = reports.filter { report in
            if let repository, report.repository != repository {
                return false
            }
            if let since, report.recordedAt < since {
                return false
            }
            return true
        }
        let hits = filtered.filter { $0.result == .hit }.count
        let partials = filtered.filter { $0.result == .partial }.count
        let misses = filtered.filter { $0.result == .miss }.count
        let restore = filtered.map(\.restoreSeconds)
        let save = filtered.map(\.saveSeconds)
        let sizes = filtered.map { Double($0.sizeBytes) }
        let persistent = filtered.filter(\.persistent)
        let persistentHits = persistent.filter { $0.result == .hit }.count
        return CacheAnalyticsSummary(
            reports: filtered.count,
            hits: hits,
            partials: partials,
            misses: misses,
            hitRate: rate(hits, of: filtered.count),
            restoreSeconds: DurationPercentiles.of(restore),
            restoreTotalSeconds: total(restore),
            saveSeconds: DurationPercentiles.of(save),
            saveTotalSeconds: total(save),
            sizeBytes: DurationPercentiles.of(sizes),
            sizeTotalBytes: total(filtered.map(\.sizeBytes)),
            persistentReports: persistent.count,
            persistentHitRate: rate(persistentHits, of: persistent.count),
            slowSetup: slowSetup(reports: filtered, jobs: jobs)
        )
    }

    public static func selective(
        reports: [SelectiveHookRecord],
        jobs: [JobRecord]
    ) -> SelectiveAnalyticsSummary {
        let skipped = reports.filter { $0.outcome == .skipped }
        let reduced = reports.filter { $0.outcome == .reduced }
        let jobsByID = Dictionary(jobs.map { ("\($0.repository)#\($0.jobID)", $0) }, uniquingKeysWith: { _, new in new })
        var saved: [Double] = []
        let skippedRows = skipped.map { report -> SelectiveSkippedRow in
            let estimate = savedSeconds(for: report, jobsByID: jobsByID)
            if let estimate {
                saved.append(estimate)
            }
            return SelectiveSkippedRow(
                repository: report.repository, jobID: report.jobID, step: report.step, stepName: report.stepName,
                estimatedSavedSeconds: estimate
            )
        }
        let reducedRows = reduced.map { report -> SelectiveReducedRow in
            let estimate = savedSeconds(for: report, jobsByID: jobsByID)
            if let estimate {
                saved.append(estimate)
            }
            return SelectiveReducedRow(
                repository: report.repository, jobID: report.jobID, step: report.step, stepName: report.stepName,
                testsRun: report.testsRun ?? 0, testsSkipped: report.testsSkipped ?? 0, estimatedSavedSeconds: estimate
            )
        }
        let reported = Set(reports.map(\.repository))
        let unknown = Set(jobs.map(\.repository)).subtracting(reported).sorted()
        return SelectiveAnalyticsSummary(
            skippedJobs: skippedRows.sorted { ($0.repository, $0.jobID) < ($1.repository, $1.jobID) },
            reducedRuns: reducedRows.sorted { ($0.repository, $0.jobID) < ($1.repository, $1.jobID) },
            testsRun: total(reduced.compactMap(\.testsRun)),
            testsSkipped: total(reduced.compactMap(\.testsSkipped)),
            estimatedSavedSeconds: saved.isEmpty ? nil : total(saved),
            unknownRepositories: unknown
        )
    }
}

public struct CacheAnalyticsSummary: Equatable, Sendable {
    public var reports: Int
    public var hits: Int
    public var partials: Int
    public var misses: Int
    public var hitRate: Double?
    public var restoreSeconds: DurationPercentiles
    public var restoreTotalSeconds: Double
    public var saveSeconds: DurationPercentiles
    public var saveTotalSeconds: Double
    public var sizeBytes: DurationPercentiles
    public var sizeTotalBytes: Int
    public var persistentReports: Int
    public var persistentHitRate: Double?
    public var slowSetup: [SlowSetupJob]
}

public struct SlowSetupJob: Equatable, Sendable {
    public var repository: String
    public var jobID: Int
    public var setupSeconds: Double
    public var hitRate: Double
}

public struct SelectiveAnalyticsSummary: Equatable, Sendable {
    public var skippedJobs: [SelectiveSkippedRow]
    public var reducedRuns: [SelectiveReducedRow]
    public var testsRun: Int
    public var testsSkipped: Int
    public var estimatedSavedSeconds: Double?
    public var unknownRepositories: [String]
}

public struct SelectiveSkippedRow: Equatable, Sendable {
    public var repository: String
    public var jobID: Int
    public var step: Int?
    public var stepName: String?
    public var estimatedSavedSeconds: Double?
}

public struct SelectiveReducedRow: Equatable, Sendable {
    public var repository: String
    public var jobID: Int
    public var step: Int?
    public var stepName: String?
    public var testsRun: Int
    public var testsSkipped: Int
    public var estimatedSavedSeconds: Double?
}

private extension HookAnalytics {
    static func rate(_ hits: Int, of total: Int) -> Double? {
        guard total > 0 else {
            return nil
        }
        return Double(hits) / Double(total)
    }

    static func savedSeconds(for report: SelectiveHookRecord, jobsByID: [String: JobRecord]) -> Double? {
        if let reported = report.estimatedSavedSeconds {
            return reported
        }
        return jobsByID["\(report.repository)#\(report.jobID)"]?.occupiedSeconds
    }

    static func slowSetup(reports: [CacheHookRecord], jobs: [JobRecord]) -> [SlowSetupJob] {
        let jobsByID = Dictionary(jobs.map { ("\($0.repository)#\($0.jobID)", $0) }, uniquingKeysWith: { _, new in new })
        var byJob: [String: [CacheHookRecord]] = [:]
        for report in reports {
            byJob["\(report.repository)#\(report.jobID)", default: []].append(report)
        }
        var rows: [SlowSetupJob] = []
        for (key, jobReports) in byJob {
            let hits = jobReports.filter { $0.result == .hit }.count
            guard let hitRate = rate(hits, of: jobReports.count), hitRate < lowHitRate else {
                continue
            }
            let setup = setupSeconds(job: jobsByID[key], reports: jobReports)
            guard let setup else {
                continue
            }
            let parts = key.split(separator: "#", maxSplits: 1)
            guard parts.count == 2, let jobID = Int(parts[1]) else {
                continue
            }
            rows.append(SlowSetupJob(repository: String(parts[0]), jobID: jobID, setupSeconds: setup, hitRate: hitRate))
        }
        let durations = rows.map(\.setupSeconds).sorted()
        guard let cutoff = DurationPercentiles.of(durations).p90 else {
            return []
        }
        return rows.filter { $0.setupSeconds >= cutoff }.sorted { ($0.repository, $0.jobID) < ($1.repository, $1.jobID) }
    }

    static func setupSeconds(job: JobRecord?, reports: [CacheHookRecord]) -> Double? {
        if let job {
            let linked = Set(reports.compactMap(\.step))
            let named = job.steps.filter { step in
                if linked.contains(step.number) {
                    return true
                }
                let name = step.name.lowercased()
                return name.contains("cache") || name.contains("restore") || name.contains("setup")
                    || name.contains("install") || name.contains("checkout")
            }
            let durations = named.compactMap(\.durationSeconds)
            if !durations.isEmpty {
                return total(durations)
            }
        }
        let restore = reports.map(\.restoreSeconds)
        return restore.isEmpty ? nil : total(restore)
    }

    /// A total that stays encodable: it stops at the largest finite value instead of reaching infinity.
    static func total(_ values: [Double]) -> Double {
        let sum = values.reduce(0, +)
        return sum.isFinite ? sum : (sum < 0 ? -Double.greatestFiniteMagnitude : Double.greatestFiniteMagnitude)
    }

    /// A total that stops at the largest Int instead of trapping on overflow.
    static func total(_ values: [Int]) -> Int {
        values.reduce(0) { sum, value in
            let (next, overflow) = sum.addingReportingOverflow(value)
            return overflow ? (value < 0 ? Int.min : Int.max) : next
        }
    }
}
