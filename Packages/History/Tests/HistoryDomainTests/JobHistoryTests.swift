import GitHubDomain
import HistoryDomain
import VirtualMachineDomain
import XCTest

@MainActor
final class JobHistoryTests: XCTestCase {
    func testEventsRecordedBeforeLoadingAreKeptAndSavedWithTheSavedLedger() async throws {
        let now = date("2031-05-06T12:00:00Z")
        var saved = JobHistoryLedger(host: "test-host", recordingSince: date("2031-05-01T00:00:00Z"))
        saved.record(lifecycle(.fleetStarted, .linux, "2031-05-06T09:00:00Z"))
        let store = MemoryStore(saved)
        let history = makeHistory(store: store, client: FakeHistoryClient(), now: now)

        history.record(VirtualMachineLifecycleEvent(kind: .fleetStopped, slot: nil, template: "linux-template"), pool: .linux)
        await history.load()
        await store.waitForSaves(1)

        let stored = await store.ledger
        let ledger = try XCTUnwrap(stored)
        XCTAssertEqual(ledger.lifecycle.map(\.event.kind), [.fleetStarted, .fleetStopped])
        XCTAssertEqual(ledger.recordingSince, date("2031-05-01T00:00:00Z"))
    }

    func testOverlappingLoadsMergeTheSavedLedgerOnce() async throws {
        let now = date("2031-05-06T12:00:00Z")
        var saved = JobHistoryLedger(host: "test-host", recordingSince: date("2031-05-01T00:00:00Z"))
        saved.record(lifecycle(.fleetStarted, .linux, "2031-05-06T09:00:00Z"))
        let store = MemoryStore(saved, holdsLoads: true)
        let history = makeHistory(store: store, client: FakeHistoryClient(), now: now)

        let first = Task { await history.load() }
        await store.waitForLoads(1)
        let second = Task { await history.load() }
        try await Task.sleep(for: .milliseconds(20))
        await store.releaseLoads()
        await first.value
        await second.value
        history.record(VirtualMachineLifecycleEvent(kind: .fleetStopped, slot: nil, template: "linux-template"), pool: .linux)
        while await store.ledger?.lifecycle.last?.event.kind != .fleetStopped {
            try await Task.sleep(for: .milliseconds(2))
        }

        let loads = await store.loads
        XCTAssertEqual(loads, 1)
        let stored = await store.ledger
        XCTAssertEqual(stored?.lifecycle.map(\.event.kind), [.fleetStarted, .fleetStopped])
    }

    func testFailingStorageAndRefusedAccessAreVisibleButNeverThrown() async throws {
        let client = FakeHistoryClient()
        client.tokenError = GitHubJobHistoryError.permissionNotGranted
        let store = MemoryStore(nil, failing: true)
        let history = makeHistory(store: store, client: client, now: date("2031-05-06T12:00:00Z"))

        await history.importJobs()
        history.record(VirtualMachineLifecycleEvent(kind: .fleetStarted, slot: nil, template: "linux-template"), pool: .linux)
        await store.waitForSaves(2)
        try await Task.sleep(for: .milliseconds(20))

        XCTAssertEqual(history.report.state, .permissionNotGranted)
        XCTAssertFalse(history.isImporting)
        XCTAssertEqual(history.storageProblem, "History could not be saved: disk full")
    }

    func testRecordingForTheWholeWindowThenImportingGivesValidatedAdvice() async throws {
        let synthetic = SyntheticHistory.ledger()
        let client = FakeHistoryClient()
        client.pageSize = 100
        client.runs["example-org/app"] = Dictionary(grouping: synthetic.jobs.map(Self.workflowJob), by: \.runID)
        var saved = JobHistoryLedger(host: "test-host", recordingSince: SyntheticHistory.start.addingTimeInterval(-2 * 86_400))
        for pool in RunnerPool.allCases {
            saved.record(LifecycleRecord(
                date: SyntheticHistory.start.addingTimeInterval(-86_400),
                pool: pool,
                event: VirtualMachineLifecycleEvent(kind: .fleetStarted, slot: nil, template: "template")
            ))
        }
        let history = makeHistory(store: MemoryStore(saved), client: client, now: SyntheticHistory.end)

        await history.load()
        await history.importJobs()
        let replayed = history.allocationHistory()
        let advice = AllocationAdvisor().advise(
            replayed,
            current: RunnerMix(macOS: 1, linux: 5),
            limits: SyntheticHistory.limits,
            fit: SyntheticHistory.capacity().fit
        )

        XCTAssertEqual(replayed.coverage, DateInterval(start: SyntheticHistory.start, end: SyntheticHistory.end), "retention keeps exactly the window")
        XCTAssertEqual(advice.reasons, [])
        XCTAssertEqual(advice.suggestion?.proposed, RunnerMix(macOS: 2, linux: 4))
    }

    private static func workflowJob(_ record: JobRecord) -> GitHubWorkflowJob {
        let isMac = record.pool == .macOS
        let slot = record.runnerName?.split(separator: "-").last.map(String.init) ?? "1"
        return GitHubWorkflowJob(
            id: record.jobID,
            runID: record.runID,
            runAttempt: record.runAttempt,
            workflowName: "CI",
            status: "completed",
            conclusion: "success",
            createdAt: record.createdAt,
            startedAt: record.startedAt,
            completedAt: record.completedAt,
            labels: isMac ? ["mac-label"] : ["linux-label-a"],
            runnerName: (isMac ? "mac-template-" : "linux-template-") + slot
        )
    }

    private func makeHistory(store: MemoryStore, client: FakeHistoryClient, now: Date) -> JobHistory {
        JobHistory(
            host: "test-host",
            store: store,
            client: client,
            runnerScope: { .organization },
            routing: { routing },
            now: { now }
        )
    }
}

private actor MemoryStore: JobHistoryStore {
    private(set) var ledger: JobHistoryLedger?
    private(set) var loads = 0
    private var saves = 0
    private let failing: Bool
    private var holdsLoads: Bool
    private var heldLoads: [CheckedContinuation<Void, Never>] = []

    init(_ ledger: JobHistoryLedger?, failing: Bool = false, holdsLoads: Bool = false) {
        self.ledger = ledger
        self.failing = failing
        self.holdsLoads = holdsLoads
    }

    func load() async throws -> JobHistoryLedger? {
        loads += 1
        if holdsLoads {
            await withCheckedContinuation { heldLoads.append($0) }
        }
        return ledger
    }

    func waitForLoads(_ count: Int) async {
        while loads < count {
            try? await Task.sleep(for: .milliseconds(2))
        }
    }

    func releaseLoads() {
        holdsLoads = false
        heldLoads.forEach { $0.resume() }
        heldLoads = []
    }

    func save(_ ledger: JobHistoryLedger) throws {
        saves += 1
        if failing {
            throw NSError(domain: "test", code: 1, userInfo: [NSLocalizedDescriptionKey: "disk full"])
        }
        self.ledger = ledger
    }

    func waitForSaves(_ count: Int) async {
        while saves < count {
            try? await Task.sleep(for: .milliseconds(2))
        }
    }
}
