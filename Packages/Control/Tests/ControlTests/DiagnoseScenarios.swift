import Foundation
import HistoryDomain
import VirtualMachineDomain

/// Fleets for `analytics diagnose`, each written to its own temporary folder.
enum DiagnoseScenarios {
    typealias Job = DiagnoseSeed.Job

    /// Three fresh Macs and a stale one, with job history and hook reports on this Mac, where every kind has a finding:
    /// fleet-studio's 8 vCPU / 16 GiB macOS VMs peak at 19% CPU and 4 GiB; macOS queues on local while its Linux pool
    /// is quiet; Linux queues on fleet-lab while fleet-studio idles; a nightly workflow piles onto 14:00 UTC; lint runs
    /// in duplicate; unit tests always pass with no selective reports; one cache key misses; one slow cache always hits.
    static func rich(_ folder: URL) async throws {
        let seed = DiagnoseSeed.self
        let now = Date()
        let rightSize = (0 ..< 12).map { index in
            Job(
                id: 1_000 + index, workflow: "CI", name: "build", pool: .macOS, created: seed.at(day: 1 + index % 5, hour: 10, minute: index),
                queue: 5, cpu: [100, 150, 120, 140], vcpus: 8, memory: 16 * seed.gib, peakMemory: 4 * seed.gib
            )
        }
        let macQueue = (0 ..< 15).map { index in
            Job(id: 2_000 + index, workflow: "CI", name: "ui-tests", pool: .macOS, created: seed.at(day: 1 + index % 5, hour: 15, minute: index), queue: 300)
        }
        let linuxQuiet = (0 ..< 10).map { index in
            Job(id: 2_100 + index, workflow: "CI", name: "lint", pool: .linux, created: seed.at(day: 1 + index % 5, hour: 11, minute: index), queue: 2)
        }
        let nightly = (0 ..< 25).map { index in
            Job(
                id: 3_000 + index, workflow: "Nightly", name: "integration", pool: .linux,
                created: seed.at(day: 1 + index % 5, hour: 14, minute: index), queue: 300
            )
        }
        let studio = seed.stored(
            "fleet-studio", host: "Studio Mac", jobs: rightSize.map { seed.snapshotJob($0, host: "Studio Mac") },
            hours: seed.hours(host: "Studio Mac", busy: [2: 10, 3: 10, 4: 10, 10: 35, 14: 15, 15: 15]),
            pools: seed.pools(macOS: 2, linux: 1), importedAt: now
        )
        let local = seed.stored(
            FleetLedger.thisMac, host: "Example Mac", jobs: (macQueue + linuxQuiet).map { seed.snapshotJob($0, host: "Example Mac") },
            hours: seed.hours(host: "Example Mac", busy: [2: 10, 3: 10, 4: 10, 11: 40, 15: 70]),
            pools: seed.pools(macOS: 1, linux: 1), importedAt: now
        )
        let lab = seed.stored(
            "fleet-lab", host: "Lab Mac", jobs: nightly.map { seed.snapshotJob($0, host: "Lab Mac") },
            hours: seed.hours(host: "Lab Mac", busy: [2: 10, 3: 10, 4: 10, 14: 90]),
            pools: seed.pools(macOS: 0, linux: 2), importedAt: now
        )
        let attic = seed.stored(
            "fleet-attic", host: "Attic Mac",
            jobs: [seed.snapshotJob(
                Job(id: 4_000, workflow: "CI", name: "old", pool: .macOS, created: seed.at(day: 2, hour: 1), queue: 900), host: "Attic Mac"
            )],
            hours: [], pools: seed.pools(macOS: 4, linux: 4), importedAt: now.addingTimeInterval(-3 * 3_600)
        )
        let fleet = FleetLedger(hosts: Dictionary(uniqueKeysWithValues: [studio, local, lab, attic].map { ($0.name, $0) }))
        try await seed.write(folder, fleet: fleet, jobs: localHistory(), cache: cacheReports())
    }

    static func localHistory() -> [JobRecord] {
        let seed = DiagnoseSeed.self
        let tests = JobTestRecord(total: 400, passed: 400, failed: 0, skipped: 0, failing: [], slowest: [])
        let unit = (0 ..< 12).map { index in
            seed.record(Job(
                id: 5_000 + index, workflow: "CI", name: "unit", pool: .macOS,
                created: seed.at(day: 1 + index % 5, hour: 9, minute: index * 5), queue: 20, duration: 600, tests: tests
            ))
        }
        let lint = (0 ..< 4).flatMap { pair in
            [0, 1].map { copy in
                seed.record(Job(
                    id: 6_000 + pair * 2 + copy, workflow: "CI", name: "lint", pool: .linux,
                    created: seed.at(day: 1 + pair, hour: 12, minute: 0).addingTimeInterval(Double(copy * 30)),
                    queue: 4, duration: 90, runID: 60_000 + pair * 2 + copy
                ))
            }
        }
        return (unit + lint).sorted { ($0.createdAt, $0.jobID) < ($1.createdAt, $1.jobID) }
    }

    static func cacheReports() -> [CacheHookRecord] {
        let seed = DiagnoseSeed.self
        let volatile = (0 ..< 12).map { index in
            seed.cache(7_000 + index, key: "npm-run", result: index < 2 ? .hit : .miss, restore: 5, day: 1 + index % 5)
        }
        let slow = (0 ..< 12).map { index in
            seed.cache(5_000 + index, key: "xcode-deps", result: index == 0 ? .miss : .hit, restore: 60, day: 1 + index % 5)
        }
        return volatile + slow
    }

    /// Ample, fresh data in which nothing crosses a threshold: CPU peaks at 65% and memory at 70%, queues stay at 5 s,
    /// hosts sit at 50% every hour, a quarter of test runs fail, and the one cache key hits 75% with fast restores.
    static func healthy(_ folder: URL) async throws {
        let seed = DiagnoseSeed.self
        let now = Date()
        let macOS = (0 ..< 12).map { index in
            Job(
                id: 10_000 + index, workflow: "CI", name: "build", pool: .macOS, created: seed.at(day: 1 + index % 5, hour: 10, minute: index),
                queue: 5, cpu: [200, 240, 260, 250], vcpus: 4, memory: 8 * seed.gib, peakMemory: 5_600 << 20
            )
        }
        let linux = (0 ..< 20).map { index in
            Job(id: 11_000 + index, workflow: "CI", name: "lint", pool: .linux, created: seed.at(day: 1 + index % 5, hour: 12, minute: index * 2), queue: 5)
        }
        let busy = Dictionary(uniqueKeysWithValues: (9 ... 17).map { ($0, 50.0) })
        let studio = seed.stored(
            "fleet-studio", host: "Studio Mac", jobs: macOS.map { seed.snapshotJob($0, host: "Studio Mac") },
            hours: seed.hours(host: "Studio Mac", busy: busy), pools: seed.pools(macOS: 2, linux: 1), importedAt: now
        )
        let local = seed.stored(
            FleetLedger.thisMac, host: "Example Mac", jobs: linux.map { seed.snapshotJob($0, host: "Example Mac") },
            hours: seed.hours(host: "Example Mac", busy: busy), pools: seed.pools(macOS: 1, linux: 2), importedAt: now
        )
        let history = (0 ..< 12).map { index in
            seed.record(Job(
                id: 12_000 + index, workflow: "CI", name: "unit", pool: .macOS, created: seed.at(day: 1 + index % 5, hour: 9, minute: index * 5),
                queue: 20, tests: JobTestRecord(
                    total: 400, passed: index % 4 == 0 ? 399 : 400, failed: index % 4 == 0 ? 1 : 0, skipped: 0, failing: [], slowest: []
                )
            ))
        }
        let cache = (0 ..< 12).map { index in seed.cache(12_000 + index, key: "deps", result: index % 4 == 0 ? .miss : .hit, restore: 10, day: 1 + index % 5) }
        try await seed.write(folder, fleet: FleetLedger(hosts: ["fleet-studio": studio, FleetLedger.thisMac: local]), jobs: history, cache: cache)
    }

    /// Data that exists but is too old, too thin or from an older version for every kind.
    static func thin(_ folder: URL) async throws {
        let seed = DiagnoseSeed.self
        let now = Date()
        let jobs = (0 ..< 12).map { index in
            seed.snapshotJob(
                Job(id: 8_000 + index, workflow: "CI", name: "build", pool: .macOS, created: seed.at(day: 1, hour: 10, minute: index), queue: 30),
                host: "Studio Mac"
            )
        }
        let studio = seed.stored(
            "fleet-studio", host: "Studio Mac", jobs: jobs, hours: seed.hours(host: "Studio Mac", busy: [10: 50], days: 1 ... 1),
            pools: nil, importedAt: now
        )
        let attic = seed.stored("fleet-attic", host: "Attic Mac", jobs: [], hours: [], pools: nil, importedAt: now.addingTimeInterval(-7_200))
        let history = (0 ..< 4).map { index in
            seed.record(Job(id: 9_000 + index, workflow: "CI", name: "unit", pool: .macOS, created: seed.at(day: 2, hour: index), queue: 10))
        }
        let cache = (0 ..< 3).map { index in seed.cache(9_000 + index, key: "npm", result: .miss, restore: 5, day: 2) }
        try await seed.write(
            folder, fleet: FleetLedger(hosts: ["fleet-studio": studio, "fleet-attic": attic]), jobs: history, cache: cache
        )
    }
}
