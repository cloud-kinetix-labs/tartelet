import Foundation
import VirtualMachineDomain

/// Each pool replays independently, so a candidate mix reuses the replay of each pool's count.
struct ReplayCache {
    let history: AllocationHistory
    let turnaround: TimeInterval
    private var replays: [RunnerPool: [Int: PoolReplay]] = [:]

    init(history: AllocationHistory, turnaround: TimeInterval) {
        self.history = history
        self.turnaround = turnaround
    }

    subscript(pool: RunnerPool, slots: Int) -> PoolReplay {
        mutating get {
            if let replay = replays[pool]?[slots] {
                return replay
            }
            let replay = PoolReplay(
                jobs: history.jobs[pool] ?? [],
                slots: slots,
                turnaround: turnaround,
                unavailable: history.unavailable?[pool] ?? []
            )
            replays[pool, default: [:]][slots] = replay
            return replay
        }
    }

    mutating func totalWait(_ mix: RunnerMix, in window: DateInterval) -> TimeInterval {
        RunnerPool.allCases.reduce(0) { total, pool in
            total + self[pool, mix[pool]].outcomes(in: window).reduce(0) { $0 + $1.simulatedWait }
        }
    }
}
