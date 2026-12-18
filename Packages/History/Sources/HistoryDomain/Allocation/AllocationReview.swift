import Foundation
import Observation
import VirtualMachineDomain

/// What the review step shows: both mixes against a fresh reading of the host.
public struct AllocationReviewDetails: Equatable, Sendable {
    public let current: RunnerMix
    public let proposed: RunnerMix
    public let currentFit: MixFit
    public let proposedFit: MixFit
    /// Why the suggestion can no longer be saved; nil when it can.
    public let blocker: String?

    public var canSave: Bool {
        blocker == nil
    }
}

/// Replays history on demand, then walks a suggestion through review to an explicit save of both counts.
/// Saving writes the two saved counts and nothing else: no guest starts, stops or is interrupted, and each
/// pool's next start still runs the admission's own check.
@MainActor
@Observable
public final class AllocationReview {
    public enum Phase: Equatable, Sendable {
        case idle
        case replaying
        case advised(AllocationAdvice)
        case reviewing(AllocationAdvice, AllocationReviewDetails)
        case saved(RunnerMix)
    }

    public private(set) var phase: Phase = .idle
    public private(set) var isWorking = false
    /// The last failure to read the host or save, until the next action.
    public private(set) var problem: String?

    private let history: () -> AllocationHistory
    private let currentCounts: () -> RunnerMix
    private let limits: () -> [RunnerPool: ClosedRange<Int>]
    private let readCapacity: () async throws -> AllocationCapacity
    private let save: (RunnerMix) throws -> Void
    private let advisor: AllocationAdvisor
    /// Bumped by `close()`, so a replay still running when the operator goes back shows nothing.
    private var generation = 0
    /// The import the shown advice replayed; a later import makes it stale. Only the coverage end is kept
    /// because its start follows the clock as the 28-day window slides.
    private var replayed: (lastImport: Date?, coverageEnd: Date?)

    /// - Parameters:
    ///   - readCapacity: A fresh, read-only reading of the host and the admission's reservations.
    ///   - save: Writes both saved counts together; it must leave both unchanged when it throws.
    public init(
        history: @escaping () -> AllocationHistory,
        currentCounts: @escaping () -> RunnerMix,
        limits: @escaping () -> [RunnerPool: ClosedRange<Int>],
        readCapacity: @escaping () async throws -> AllocationCapacity,
        save: @escaping (RunnerMix) throws -> Void,
        advisor: AllocationAdvisor = AllocationAdvisor()
    ) {
        self.history = history
        self.currentCounts = currentCounts
        self.limits = limits
        self.readCapacity = readCapacity
        self.save = save
        self.advisor = advisor
    }

    public func replay() async {
        guard !isWorking else {
            return
        }
        isWorking = true
        problem = nil
        phase = .replaying
        let generation = generation
        defer {
            isWorking = false
        }
        let history = history()
        replayed = Self.identity(history)
        let current = currentCounts()
        let limits = limits()
        let advisor = advisor
        let capacity: AllocationCapacity?
        do {
            capacity = try await readCapacity()
        } catch {
            capacity = nil
            problem = "Host capacity could not be read: \(error.localizedDescription)"
        }
        let advice = await Task.detached {
            advisor.advise(history, current: current, limits: limits) { mix in
                capacity?.fit(mix) ?? MixFit(requirements: nil, shortfalls: [], conditions: ["Host capacity could not be read"])
            }
        }.value
        if generation == self.generation {
            phase = .advised(advice)
        }
    }

    /// Leaves the advice; both saved counts stay as they were and the next check replays afresh.
    public func close() {
        generation += 1
        phase = .idle
        problem = nil
    }

    /// Re-reads the host so the review shows what a start would need now.
    public func review() async {
        guard case let .advised(advice) = phase, let suggestion = advice.suggestion, !isWorking else {
            return
        }
        isWorking = true
        let generation = generation
        defer {
            isWorking = false
        }
        let details = await details(advice, proposed: suggestion.proposed)
        guard generation == self.generation, case .advised = phase else {
            return
        }
        phase = .reviewing(advice, details)
    }

    /// Returns to the suggestion; both saved counts stay as they were.
    public func cancel() {
        switch phase {
        case let .reviewing(advice, _):
            phase = .advised(advice)
        case .saved:
            phase = .idle
        default:
            break
        }
        problem = nil
    }

    /// Revalidates against the saved counts and a fresh reading, then saves both counts together.
    public func confirm() async {
        guard case let .reviewing(advice, shown) = phase, !isWorking else {
            return
        }
        isWorking = true
        defer {
            isWorking = false
        }
        let generation = generation
        let fresh = await details(advice, proposed: shown.proposed)
        guard generation == self.generation, case .reviewing = phase else {
            return
        }
        guard fresh.canSave else {
            phase = .reviewing(advice, fresh)
            return
        }
        do {
            try save(fresh.proposed)
            problem = nil
            phase = .saved(fresh.proposed)
        } catch {
            problem = "The counts were not saved: \(error.localizedDescription)"
            phase = .reviewing(advice, fresh)
        }
    }
}

private extension AllocationReview {
    static func identity(_ history: AllocationHistory) -> (lastImport: Date?, coverageEnd: Date?) {
        (history.report.lastImport, history.coverage?.end)
    }

    func details(_ advice: AllocationAdvice, proposed: RunnerMix) async -> AllocationReviewDetails {
        let current = currentCounts()
        let unknown = MixFit(requirements: nil, shortfalls: [], conditions: ["Host capacity could not be read"])
        var currentFit = unknown
        var proposedFit = unknown
        do {
            let capacity = try await readCapacity()
            currentFit = capacity.fit(current)
            proposedFit = capacity.fit(proposed)
        } catch {
            problem = "Host capacity could not be read: \(error.localizedDescription)"
        }
        let blocker: String? = if current != advice.current {
            "The saved counts changed to \(current) after the replay. Replay again before saving."
        } else if Self.identity(history()) != replayed {
            "The history changed after the replay. Replay again before saving."
        } else if RunnerPool.allCases.contains(where: { limits()[$0]?.contains(proposed[$0]) != true }) {
            "The suggestion is outside the counts each pool allows now. Replay again before saving."
        } else if let condition = proposedFit.conditions.first {
            "Capacity cannot be checked now: \(condition)."
        } else if let shortfall = proposedFit.shortfalls.first {
            "The suggestion no longer fits this host. \(shortfall)."
        } else {
            nil
        }
        return AllocationReviewDetails(current: current, proposed: proposed, currentFit: currentFit, proposedFit: proposedFit, blocker: blocker)
    }
}
