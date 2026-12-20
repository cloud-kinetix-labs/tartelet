import Foundation
import Observation

/// The local fleet store: this host's snapshot plus those imported from configured Macs.
@MainActor
@Observable
public final class FleetRepository {
    public private(set) var storageProblem: String?

    @ObservationIgnored private var ledger = FleetLedger()
    @ObservationIgnored private var isLoaded = false
    @ObservationIgnored private var loading: Task<Void, Never>?
    @ObservationIgnored private var readProblemAcknowledged = false
    private let store: FleetStore
    private let now: () -> Date

    public init(store: FleetStore, now: @escaping () -> Date = Date.init) {
        self.store = store
        self.now = now
    }

    public func load() async {
        if let loading {
            return await loading.value
        }
        let loading = Task { await readSaved() }
        self.loading = loading
        await loading.value
    }

    public func snapshot() -> FleetLedger {
        ledger
    }

    /// The fleet store without loading it: the ledger in memory once loaded, else the saved file read without moving
    /// an unreadable one aside. The problem says why it could not be read.
    public func savedLedger() async -> (ledger: FleetLedger, problem: String?) {
        if isLoaded {
            return (ledger, storageProblem)
        }
        do {
            return (try await store.read() ?? FleetLedger(), nil)
        } catch {
            return (FleetLedger(), "Saved fleet snapshots could not be read: \(error.localizedDescription)")
        }
    }

    public func importSnapshot(_ snapshot: AnalyticsSnapshot, named name: String) async {
        await apply { ledger, now in
            ledger.importSnapshot(snapshot, named: name, reachable: true, now: now)
        }
    }

    /// Applies several ledger changes and writes the store once.
    public func apply(_ change: (inout FleetLedger, Date) -> Void) async {
        await load()
        change(&ledger, now())
        await persist()
    }

    /// Lets a later successful save clear a read failure that a reply has already reported.
    public func acknowledgeStorageProblem() {
        if storageProblem?.hasPrefix("Saved fleet snapshots could not be read") == true {
            readProblemAcknowledged = true
        }
    }

    public func retainHosts(named names: Set<String>) async {
        await load()
        let before = ledger
        ledger.retainHosts(named: names)
        if ledger != before {
            await persist()
        }
    }

    public func markUnreachable(_ name: String) async {
        await load()
        ledger.markUnreachable(name)
        await persist()
    }

    public func markNonLocal(_ name: String) async {
        await load()
        ledger.markNonLocal(name)
        await persist()
    }

    /// Moves every stored snapshot back by `interval`, so a test can make a host stale.
    public func ageSnapshots(by interval: TimeInterval) async {
        await load()
        for (name, stored) in ledger.hosts {
            var next = stored
            if let exported = stored.snapshot?.exportedAt {
                next.snapshot?.exportedAt = exported.addingTimeInterval(-interval)
            }
            if let last = stored.lastSnapshotAt {
                next.lastSnapshotAt = last.addingTimeInterval(-interval)
            }
            if let imported = stored.importedAt {
                next.importedAt = imported.addingTimeInterval(-interval)
            }
            ledger.hosts[name] = next
        }
        await persist()
    }
}

private extension FleetRepository {
    func readSaved() async {
        do {
            if let saved = try await store.load() {
                ledger = saved
            }
            storageProblem = nil
        } catch {
            storageProblem = "Saved fleet snapshots could not be read: \(error.localizedDescription)"
            readProblemAcknowledged = false
        }
        isLoaded = true
    }

    func persist() async {
        guard isLoaded else {
            return
        }
        do {
            try await store.save(ledger)
            if storageProblem?.hasPrefix("Fleet snapshots could not be saved") == true {
                storageProblem = nil
            } else if readProblemAcknowledged,
                      storageProblem?.hasPrefix("Saved fleet snapshots could not be read") == true {
                storageProblem = nil
                readProblemAcknowledged = false
            }
        } catch {
            storageProblem = "Fleet snapshots could not be saved: \(error.localizedDescription)"
        }
    }
}
