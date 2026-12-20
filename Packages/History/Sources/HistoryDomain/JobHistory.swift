import Foundation
import GitHubDomain
import Observation
import VirtualMachineDomain

public protocol JobHistoryStore: Sendable {
    /// Nil when nothing has been saved yet.
    func load() async throws -> JobHistoryLedger?
    /// What is saved, without changing the file: nothing expires, nothing is written, and an unreadable file stays put.
    func read() async throws -> JobHistoryLedger?
    func save(_ ledger: JobHistoryLedger) async throws
}

public extension JobHistoryStore {
    func read() async throws -> JobHistoryLedger? {
        try await load()
    }
}

/// The app's job history: records fleet lifecycle events as they happen and imports GitHub jobs
/// only when asked. Nothing here can fail, block or delay a runner start.
@MainActor
@Observable
public final class JobHistory {
    public private(set) var report: JobHistoryReport
    public private(set) var isImporting = false
    /// Why the last save or load failed, until one succeeds.
    public private(set) var storageProblem: String?

    @ObservationIgnored private var ledger: JobHistoryLedger
    @ObservationIgnored private var isLoaded = false
    @ObservationIgnored private var loading: Task<Void, Never>?
    @ObservationIgnored private var saving: Task<Void, Never>?
    private let store: JobHistoryStore
    private let client: GitHubJobHistoryClient
    private let runnerScope: () -> GitHubRunnerScope
    private let routing: () -> [PoolRouting]
    private let now: () -> Date

    public init(
        host: String,
        store: JobHistoryStore,
        client: GitHubJobHistoryClient,
        runnerScope: @escaping () -> GitHubRunnerScope,
        routing: @escaping () -> [PoolRouting],
        now: @escaping () -> Date = Date.init
    ) {
        self.store = store
        self.client = client
        self.runnerScope = runnerScope
        self.routing = routing
        self.now = now
        ledger = JobHistoryLedger(host: host, recordingSince: now())
        report = JobHistoryReport(ledger: ledger, now: now())
    }

    /// Reads the saved ledger once, keeping any events recorded before it finished. Overlapping
    /// callers wait for the same read, so the saved ledger is merged only once.
    public func load() async {
        if let loading {
            return await loading.value
        }
        let loading = Task { await readSavedLedger() }
        self.loading = loading
        await loading.value
    }

    public func record(_ event: VirtualMachineLifecycleEvent, pool: RunnerPool) {
        ledger.record(LifecycleRecord(date: now(), pool: pool, event: event))
        persist()
        refreshReport()
    }

    /// Keeps the peaks of a snapshot admission already read. Takes no measurement of its own, and
    /// saves only when a peak or the hour changes, so a start held for hours does not rewrite the file.
    public func recordResources(_ sample: ResourceSample) {
        if ledger.recordResources(sample, at: now()) {
            persist()
            refreshReport()
        }
    }

    @discardableResult
    public func importJobs() async -> JobHistoryImportSummary {
        guard !isImporting else {
            return JobHistoryImportSummary(added: 0, updated: 0, jobs: ledger.jobs.count, outcome: ledger.lastImport?.outcome ?? .complete)
        }
        isImporting = true
        defer {
            isImporting = false
        }
        await load()
        let before = Dictionary(uniqueKeysWithValues: ledger.jobs.map { (JobIdentity($0), $0) })
        let result = await JobHistoryImporter(client: client).fetch(
            after: ledger,
            runnerScope: runnerScope(),
            routing: routing(),
            now: now()
        )
        ledger.apply(result)
        persist()
        refreshReport()
        var added = 0
        var updated = 0
        for job in result.jobs {
            if let previous = before[JobIdentity(job)] {
                if previous != job {
                    updated += 1
                }
            } else {
                added += 1
            }
        }
        return JobHistoryImportSummary(added: added, updated: updated, jobs: ledger.jobs.count, outcome: result.outcome)
    }

    /// What a replay reads, taken now; the replay itself runs on demand and away from the main actor.
    public func allocationHistory() -> AllocationHistory {
        AllocationHistory(ledger: ledger, now: now())
    }

    public var recordedJobs: [JobRecord] {
        ledger.jobs
    }

    public var queuedJobCount: Int {
        ledger.jobs.filter { $0.status == .queued }.count
    }

    public func job(id: Int) -> JobRecord? {
        ledger.jobs.first { $0.jobID == id }
    }

    /// The ledger analytics reads: stored jobs, lifecycle events and the recording start.
    public var historyLedger: JobHistoryLedger {
        ledger
    }

    /// The attempt this runner is executing, or the completed attempt whose window covers `date`.
    public func jobRunning(on runner: String, at date: Date) -> JobRecord? {
        let matches = ledger.jobs.filter { $0.ranHere && $0.runnerName == runner }
        if let live = matches.first(where: { $0.status == .inProgress }) {
            return live
        }
        return matches
            .filter { TelemetryLedger.covers($0, at: date) }
            .max { ($0.startedAt ?? .distantPast) < ($1.startedAt ?? .distantPast) }
    }

    /// Imported jobs without loading: the ledger in memory once loaded, else the saved file read without expiring,
    /// saving or moving it. Callers that must change nothing read this instead of calling `load()`. The problem says
    /// why the saved file could not be read.
    public func savedJobs() async -> (jobs: [JobRecord], problem: String?) {
        if isLoaded {
            return (ledger.jobs, storageProblem.flatMap { $0.hasPrefix(Self.readProblemPrefix) ? $0 : nil })
        }
        do {
            return (try await store.read()?.jobs ?? [], nil)
        } catch {
            return ([], "\(Self.readProblemPrefix): \(error.localizedDescription)")
        }
    }

    private static let readProblemPrefix = "Saved history could not be read"

    public func refreshReport() {
        report = JobHistoryReport(ledger: ledger, now: now())
    }
}

private extension JobHistory {
    func readSavedLedger() async {
        do {
            if let saved = try await store.load() {
                var merged = saved.merging(lifecycleOf: ledger)
                merged.host = ledger.host
                ledger = merged
            }
            storageProblem = nil
        } catch {
            // An unreadable file is set aside by the store rather than blocking history; say so once.
            storageProblem = "\(Self.readProblemPrefix): \(error.localizedDescription)"
        }
        isLoaded = true
        ledger.expire(now: now())
        persist()
        refreshReport()
    }

    /// Saves in order; a failed save is reported but never retried in a loop.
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
                let message = "History could not be saved: \(error.localizedDescription)"
                await MainActor.run { self.storageProblem = message }
            }
        }
    }

    func clearSaveProblem() {
        if storageProblem?.hasPrefix("History could not be saved") == true {
            storageProblem = nil
        }
    }
}

/// How many stored attempts one import added or changed.
public struct JobHistoryImportSummary: Equatable, Sendable {
    public var added: Int
    public var updated: Int
    public var jobs: Int
    public var outcome: ImportOutcome

    public init(added: Int, updated: Int, jobs: Int, outcome: ImportOutcome) {
        self.added = added
        self.updated = updated
        self.jobs = jobs
        self.outcome = outcome
    }

    public var state: String {
        switch outcome {
        case .complete:
            "complete"
        case .partial:
            "partial"
        case .permissionNotGranted:
            "permissionNotGranted"
        case .failed:
            "failed"
        }
    }
}

private struct JobIdentity: Hashable {
    var repository: String
    var jobID: Int

    init(_ job: JobRecord) {
        repository = job.repository
        jobID = job.jobID
    }
}
