import Foundation
import HistoryDomain
import VirtualMachineDomain

/// A complete 28-day ledger whose observed waits match one macOS slot and five Linux slots.
/// Replayed from a current mix of 1 macOS and 5 Linux, the advisor proposes 2 and 4.
enum AllocationHistorySeed {
    static func ledger(endingAt end: Date) -> JobHistoryLedger {
        let start = end.addingTimeInterval(-28 * 86_400)
        var ledger = JobHistoryLedger(host: "example-host", recordingSince: start.addingTimeInterval(-86_400))
        for pool in RunnerPool.allCases {
            let started = VirtualMachineLifecycleEvent(kind: .fleetStarted, slot: nil, template: "template")
            ledger.record(LifecycleRecord(date: start.addingTimeInterval(-3_600), pool: pool, event: started))
        }
        var jobs: [JobRecord] = []
        var seed: UInt64 = 42
        func noise(_ range: Int) -> Double {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Double(Int((seed >> 33) % UInt64(range)))
        }
        var id = 1_000
        let observed = (macOS: 1, linux: 5)
        for day in 0 ..< 28 {
            let bursts = [
                (hour: 9.0, macOS: 2, linux: 5),
                (hour: 12.0, macOS: 2, linux: 4),
                (hour: 15.0, macOS: 2, linux: 4),
                (hour: 18.0, macOS: 2, linux: 4)
            ]
            for burst in bursts {
                let arrival = start.addingTimeInterval(Double(day) * 86_400 + burst.hour * 3_600 + noise(120))
                for (pool, count, slots) in [
                    (RunnerPool.macOS, burst.macOS, observed.macOS),
                    (RunnerPool.linux, burst.linux, observed.linux)
                ] {
                    var free = Array(repeating: arrival, count: slots)
                    for _ in 0 ..< count {
                        id += 1
                        let duration = (pool == .macOS ? 1_800.0 : 1_200.0) + noise(300)
                        let slot = free.indices.min { free[$0] < free[$1] }!
                        let begin = max(arrival, free[slot])
                        free[slot] = begin.addingTimeInterval(duration + 60)
                        let wait = begin.timeIntervalSince(arrival) + noise(5)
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
        ledger.apply(JobImport(
            date: end, jobs: [], covered: ["example-org/app": DateInterval(start: start, end: end)], outcome: .complete
        ))
        return ledger
    }
}

extension World {
    /// Loads a 28-day ledger the allocation advisor can replay, with the stub templates already on the host.
    func seedAllocationHistory(endingAt end: Date = Date()) {
        historyStore.ledger = AllocationHistorySeed.ledger(endingAt: end)
    }
}
