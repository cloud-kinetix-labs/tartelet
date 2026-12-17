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
    private var saves = 0
    private let failing: Bool

    init(_ ledger: JobHistoryLedger?, failing: Bool = false) {
        self.ledger = ledger
        self.failing = failing
    }

    func load() throws -> JobHistoryLedger? {
        ledger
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
