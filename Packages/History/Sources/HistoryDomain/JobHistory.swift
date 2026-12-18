import Foundation
import GitHubDomain
import Observation
import VirtualMachineDomain

public protocol JobHistoryStore: Sendable {
    /// Nil when nothing has been saved yet.
    func load() async throws -> JobHistoryLedger?
    func save(_ ledger: JobHistoryLedger) async throws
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

    public func importJobs() async {
        guard !isImporting else {
            return
        }
        isImporting = true
        defer {
            isImporting = false
        }
        await load()
        let result = await JobHistoryImporter(client: client).fetch(
            after: ledger,
            runnerScope: runnerScope(),
            routing: routing(),
            now: now()
        )
        ledger.apply(result)
        persist()
        refreshReport()
    }

    /// What a replay reads, taken now; the replay itself runs on demand and away from the main actor.
    public func allocationHistory() -> AllocationHistory {
        AllocationHistory(ledger: ledger, now: now())
    }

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
            storageProblem = "Saved history could not be read: \(error.localizedDescription)"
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
