import Foundation
@testable import HistoryDomain
import VirtualMachineDomain

/// Invented 28-day histories. No real repository, host, runner or timing.
enum SyntheticHistory {
    static let end = date("2031-06-01T00:00:00Z")
    static let start = end.addingTimeInterval(-28 * 86_400)

    struct Burst {
        var hour: Double
        var macOS: Int
        var linux: Int
    }

    /// Each day has bursts of jobs that arrive together. The observed start times are what one macOS slot and
    /// five Linux slots, 60 seconds apart, would give, plus a few seconds of noise and `linuxExtraWait`.
    static func ledger(
        days: Range<Int> = 0 ..< 28,
        bursts: (Int) -> [Burst] = defaultBursts,
        linuxExtraWait: TimeInterval = 0,
        observedSlots: RunnerMix = RunnerMix(macOS: 1, linux: 5),
        recordAvailability: Bool = true,
        outcome: ImportOutcome = .complete
    ) -> JobHistoryLedger {
        var ledger = JobHistoryLedger(host: "example-host", recordingSince: recordAvailability ? start.addingTimeInterval(-86_400) : end)
        if recordAvailability {
            for pool in RunnerPool.allCases {
                ledger.record(LifecycleRecord(date: start.addingTimeInterval(-3_600), pool: pool, event: VirtualMachineLifecycleEvent(kind: .fleetStarted, slot: nil, template: "template")))
            }
        }
        var jobs: [JobRecord] = []
        var seed: UInt64 = 42
        func noise(_ range: Int) -> Double {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Double(Int((seed >> 33) % UInt64(range)))
        }
        var id = 1_000
        for day in days {
            for burst in bursts(day) {
                let arrival = start.addingTimeInterval(Double(day) * 86_400 + burst.hour * 3_600 + noise(120))
                for (pool, count) in [(RunnerPool.macOS, burst.macOS), (.linux, burst.linux)] {
                    var free = Array(repeating: arrival, count: observedSlots[pool])
                    for _ in 0 ..< count {
                        id += 1
                        let duration = (pool == .macOS ? 1_800 : 1_200) + noise(300)
                        let slot = free.indices.min { free[$0] < free[$1] }!
                        let begin = max(arrival, free[slot])
                        free[slot] = begin.addingTimeInterval(duration + 60)
                        let wait = begin.timeIntervalSince(arrival) + noise(5) + (pool == .linux ? linuxExtraWait : 0)
                        jobs.append(JobRecord(
                            repository: "example-org/app",
                            jobID: id,
                            runID: id,
                            runAttempt: 1,
                            workflow: "CI",
                            pool: pool,
                            ranHere: true,
                            status: .completed,
                            conclusion: "success",
                            createdAt: arrival,
                            startedAt: arrival.addingTimeInterval(wait),
                            completedAt: arrival.addingTimeInterval(wait + duration),
                            runnerName: "\(pool.rawValue)-template-\(slot + 1)"
                        ))
                    }
                }
            }
        }
        ledger.upsert(jobs)
        ledger.apply(JobImport(date: end, jobs: [], covered: ["example-org/app": DateInterval(start: start, end: end)], outcome: outcome))
        return ledger
    }

    /// Four bursts a day of two macOS and four Linux jobs; one burst a day brings a fifth Linux job.
    static func defaultBursts(_ day: Int) -> [Burst] {
        [Burst(hour: 9, macOS: 2, linux: 5), Burst(hour: 12, macOS: 2, linux: 4), Burst(hour: 15, macOS: 2, linux: 4), Burst(hour: 18, macOS: 2, linux: 4)]
    }

    static let macTemplate = GuestSpec(os: .macOS, cpuCount: 3, memoryBytes: 4 << 30)
    static let linuxTemplate = GuestSpec(os: .linux, cpuCount: 2, memoryBytes: 4 << 30)

    /// The capacity estimate's illustrative host: 18 cores and 36 GiB, ample separate disks, no other guests.
    static func capacity(
        cores: Int = 18,
        guests: GuestInventory = .known([]),
        vmFreeBytes: UInt64 = 1 << 40,
        committed: [ManagedGuest] = []
    ) -> AllocationCapacity {
        let gib = UInt64(1) << 30
        return AllocationCapacity(
            policy: CapacityPolicy(),
            snapshot: HostSnapshot(
                physicalCPUCount: cores,
                physicalMemoryBytes: 36 * gib,
                memoryPressure: .normal,
                guests: guests,
                storage: [
                    .virtualMachines: StorageLocation(volume: "vm", container: "vm-disk", containerFreeBytes: vmFreeBytes, volumeAvailableBytes: vmFreeBytes),
                    .cache: StorageLocation(volume: "vm", container: "vm-disk", containerFreeBytes: vmFreeBytes, volumeAvailableBytes: vmFreeBytes),
                    .startup: StorageLocation(volume: "startup", container: "startup-disk", containerFreeBytes: 500 * gib, volumeAvailableBytes: 500 * gib)
                ],
                managedVirtualMachinesDirectory: "/vms",
                template: linuxTemplate
            ),
            templates: [.macOS: macTemplate, .linux: linuxTemplate],
            committed: committed
        )
    }

    static let limits: [RunnerPool: ClosedRange<Int>] = [.macOS: 0 ... 2, .linux: 0 ... 8]
}
