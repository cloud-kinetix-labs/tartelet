import Foundation
import HistoryDomain
import VirtualMachineDomain

/// Fleets built to tempt `analytics diagnose` into advice its evidence does not support.
enum DiagnoseEvidenceScenarios {
    typealias Job = DiagnoseSeed.Job
    static let seed = DiagnoseSeed.self

    static func macJobs(_ base: Int, count: Int, memory: UInt64, pressure: Bool = false, peak: (Int) -> UInt64?) -> [Job] {
        (0 ..< count).map { index in
            Job(
                id: base + index, workflow: "CI", name: "build", pool: .macOS, created: seed.at(day: 1 + index % 5, hour: 10, minute: index),
                queue: 5, cpu: [200, 240, 260, 250], vcpus: 4, memory: memory, peakMemory: peak(index), pressure: pressure
            )
        }
    }

    /// Three Macs whose CPU sits at 65%. fleet-pressure's VMs use a third of 6 GiB while the host reports memory
    /// pressure; fleet-full's VMs fill 98% of 8 GiB with no host pressure; fleet-sparse has memory readings from
    /// only 2 of its 12 jobs, both near full.
    static func memory(_ folder: URL) async throws {
        let now = Date()
        let pressure = macJobs(20_000, count: 12, memory: 6 * seed.gib, pressure: true) { _ in 2 * seed.gib }
        let full = macJobs(21_000, count: 30, memory: 8 * seed.gib) { _ in 8_028 << 20 }
        let sparse = macJobs(22_000, count: 12, memory: 8 * seed.gib) { $0 < 2 ? 8_000 << 20 : nil }
        let hosts = [("fleet-pressure", pressure), ("fleet-full", full), ("fleet-sparse", sparse)].map { name, jobs in
            seed.stored(
                name, host: name, jobs: jobs.map { seed.snapshotJob($0, host: name) }, hours: [], pools: seed.pools(macOS: 1, linux: 1),
                importedAt: now
            )
        }
        try await seed.write(folder, fleet: ledger(hosts), jobs: [], cache: [])
    }

    /// macOS queues 300 s across the fleet, mostly on fleet-studio, which is at its VM limit. On local, one macOS job
    /// queued and one Linux job did not, and the only hourly reading is a quiet one from a single day.
    static func thinPoolMix(_ folder: URL) async throws {
        let now = Date()
        let busy = (0 ..< 20).map { index in
            Job(id: 23_000 + index, workflow: "CI", name: "ui", pool: .macOS, created: seed.at(day: 1 + index % 5, hour: 15, minute: index), queue: 300)
        }
        let studio = seed.stored(
            "fleet-studio", host: "Studio Mac", jobs: busy.map { seed.snapshotJob($0, host: "Studio Mac") },
            hours: seed.hours(host: "Studio Mac", busy: [15: 80]), pools: seed.pools(macOS: 2, linux: 0), importedAt: now
        )
        let localJobs = [
            Job(id: 23_100, workflow: "CI", name: "ui", pool: .macOS, created: seed.at(day: 2, hour: 15), queue: 300),
            Job(id: 23_101, workflow: "CI", name: "lint", pool: .linux, created: seed.at(day: 2, hour: 11), queue: 2)
        ]
        let local = seed.stored(
            FleetLedger.thisMac, host: "Example Mac", jobs: localJobs.map { seed.snapshotJob($0, host: "Example Mac") },
            hours: seed.hours(host: "Example Mac", busy: [3: 10], days: 2 ... 2), pools: seed.pools(macOS: 1, linux: 1), importedAt: now
        )
        try await seed.write(folder, fleet: ledger([studio, local]), jobs: [], cache: [])
    }

    /// Linux queues on fleet-lab. fleet-studio is the quietest Mac with room; fleet-other has room too; fleet-old
    /// runs an older version whose snapshot has no pool sizes.
    static func rebalanceForHost(_ folder: URL) async throws {
        let now = Date()
        let queued = (0 ..< 25).map { index in
            Job(
                id: 24_000 + index, workflow: "Nightly", name: "integration", pool: .linux,
                created: seed.at(day: 1 + index % 5, hour: 14, minute: index), queue: 300
            )
        }
        let lab = seed.stored(
            "fleet-lab", host: "Lab Mac", jobs: queued.map { seed.snapshotJob($0, host: "Lab Mac") },
            hours: seed.hours(host: "Lab Mac", busy: [14: 90]), pools: seed.pools(macOS: 0, linux: 2), importedAt: now
        )
        let studio = seed.stored(
            "fleet-studio", host: "Studio Mac", jobs: [], hours: seed.hours(host: "Studio Mac", busy: [14: 15]),
            pools: seed.pools(macOS: 0, linux: 1), importedAt: now
        )
        let other = seed.stored(
            "fleet-other", host: "Other Mac", jobs: [], hours: seed.hours(host: "Other Mac", busy: [14: 30]),
            pools: seed.pools(macOS: 0, linux: 1), importedAt: now
        )
        let old = seed.stored("fleet-old", host: "Old Mac", jobs: [], hours: seed.hours(host: "Old Mac", busy: [14: 5]), pools: nil, importedAt: now)
        try await seed.write(folder, fleet: ledger([lab, studio, other, old]), jobs: [], cache: [])
    }

    /// Local history where every quick second run was cancelled, or has no job name, and a cache that always hits
    /// slowly while no job history exists to say which pool restored it.
    static func localOnly(_ folder: URL, history: Bool) async throws {
        var jobs: [JobRecord] = []
        if history {
            for pair in 0 ..< 4 {
                for copy in 0 ... 1 {
                    jobs.append(seed.record(Job(
                        id: 25_000 + pair * 2 + copy, workflow: "CI", name: "lint", pool: .linux,
                        created: seed.at(day: 1 + pair, hour: 12).addingTimeInterval(Double(copy * 30)), queue: 4,
                        runID: 250_000 + pair * 2 + copy, conclusion: copy == 0 ? "cancelled" : "success"
                    )))
                    jobs.append(seed.record(Job(
                        id: 25_100 + pair * 2 + copy, workflow: "CI", name: nil, pool: .linux,
                        created: seed.at(day: 1 + pair, hour: 13).addingTimeInterval(Double(copy * 30)), queue: 4,
                        runID: 251_000 + pair * 2 + copy
                    )))
                }
            }
        }
        let cache = (0 ..< 12).map { index in
            seed.cache(26_000 + index, key: "xcode-deps", result: index == 0 ? .miss : .hit, restore: 60, day: 1 + index % 5)
        }
        try await seed.write(folder, fleet: nil, jobs: jobs.sorted { ($0.createdAt, $0.jobID) < ($1.createdAt, $1.jobID) }, cache: cache)
    }

    /// One Mac that the hosts file reaches by two names, fleet-a and fleet-b, both imported with the same hostID: 30 macOS
    /// jobs that fill their VM memory, five days of hourly readings and pool sizes. fleet-mine is a second name for this
    /// Mac, and sorts before `local`.
    static func aliases(_ folder: URL) async throws {
        let now = Date()
        let jobs = macJobs(27_100, count: 30, memory: 8 * seed.gib) { _ in 8_028 << 20 }
        let names = [("fleet-a", "host-same"), ("fleet-b", "host-same"), ("fleet-mine", "host-local"), (FleetLedger.thisMac, "host-local")]
        let hosts = names.map { name, hostID in
            seed.stored(
                name, host: hostID, jobs: hostID == "host-same" ? jobs.map { seed.snapshotJob($0, host: hostID) } : [],
                hours: seed.hours(host: hostID, busy: [10: 70, 11: 20]), pools: seed.pools(macOS: 1, linux: 1), importedAt: now,
                hostID: hostID
            )
        }
        try await seed.write(folder, fleet: ledger(hosts), jobs: [], cache: [])
    }

    static func ledger(_ hosts: [StoredHostSnapshot]) -> FleetLedger {
        FleetLedger(hosts: Dictionary(uniqueKeysWithValues: hosts.map { ($0.name, $0) }))
    }
}
