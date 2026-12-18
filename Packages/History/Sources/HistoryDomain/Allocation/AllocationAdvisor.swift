import Foundation
import VirtualMachineDomain

/// The current mix replayed against what happened, in one pool and one window.
public struct PoolComparison: Equatable, Sendable {
    public enum Window: String, Equatable, Sendable {
        /// Whatever coverage exists, when it is too short to split. Shown, never acted on.
        case diagnostic
        case training
        case validation
    }

    public let pool: RunnerPool
    public let window: Window
    public let jobs: Int
    public let observedP90: TimeInterval?
    /// Infinite when the pool has no slot to serve its jobs.
    public let simulatedP90: TimeInterval?
    public let errorLimit: TimeInterval?

    public var error: TimeInterval? {
        guard let observedP90, let simulatedP90 else {
            return nil
        }
        return abs(observedP90 - simulatedP90)
    }

    public var isWithinLimit: Bool {
        guard let error, let errorLimit else {
            return false
        }
        return error <= errorLimit
    }
}

public struct PoolForecast: Equatable, Sendable {
    public let pool: RunnerPool
    public let currentCount: Int
    public let proposedCount: Int
    /// What jobs actually waited in the validation week.
    public let observedP90: TimeInterval?
    public let currentP90: TimeInterval?
    public let projectedP90: TimeInterval?
    /// How far the replay of the current mix missed the observed 90th percentile in the validation week.
    public let modelError: TimeInterval?
    /// Simulated wait of all the pool's jobs in the validation week.
    public let currentTotalWait: TimeInterval
    public let projectedTotalWait: TimeInterval

    /// Slower in either measure: a longer 90th percentile or more total wait.
    public var isSlower: Bool {
        projectedTotalWait > currentTotalWait || (projectedP90 ?? 0) > (currentP90 ?? 0)
    }
}

public struct AllocationSuggestion: Equatable, Sendable {
    public let proposed: RunnerMix
    public let trainingWindow: DateInterval
    public let validationWindow: DateInterval
    public let pools: [PoolForecast]
    /// Total simulated wait of both pools in the validation week.
    public let currentTotalWait: TimeInterval
    public let proposedTotalWait: TimeInterval
    /// Share of total wait saved in each of the three training weeks and the validation week.
    public let weeklySavingShares: [Double]

    public var totalWaitChange: TimeInterval {
        proposedTotalWait - currentTotalWait
    }

    /// The spread of the weekly savings: the uncertainty shown beside the forecast.
    public var savingRange: ClosedRange<Double> {
        (weeklySavingShares.min() ?? 0) ... (weeklySavingShares.max() ?? 0)
    }
}

public enum WithheldReason: Equatable, Sendable {
    case noHistory
    case importIncomplete(JobHistoryReport.State)
    case shortCoverage(TimeInterval, needed: TimeInterval)
    case availabilityNotRecorded
    case availabilityDiscontinuity(RunnerPool, Int)
    case ambiguousEligibility(Int, of: Int)
    case ranElsewhere(RunnerPool, Int, of: Int)
    case tooFewJobs(RunnerPool, PoolComparison.Window, Int, needed: Int)
    case baselineMiss(PoolComparison)
    case capacityUnknown([String])
    case noAlternative
    case tie
    case noBetterMix
    case poolLimit(RunnerMix, RunnerPool, slowdown: TimeInterval, limit: TimeInterval)
    case smallSaving(RunnerMix, saved: TimeInterval, needed: TimeInterval)
    case unstable(RunnerMix, week: Int, saved: TimeInterval)
    case validationShortfall(RunnerMix, saved: TimeInterval, needed: TimeInterval)
    case validationPoolLimit(RunnerMix, RunnerPool, slowdown: TimeInterval, limit: TimeInterval)
}

/// The outcome of one replay. Either a validated suggestion or the reasons to keep the current mix,
/// always with the comparisons of the current mix against what happened.
public struct AllocationAdvice: Equatable, Sendable {
    public let current: RunnerMix
    public let suggestion: AllocationSuggestion?
    /// Empty exactly when there is a suggestion.
    public let reasons: [WithheldReason]
    public let comparisons: [PoolComparison]
    /// True when no lifecycle events cover the period, so the replay assumed both pools were always available.
    public let assumedAlwaysAvailable: Bool
}

/// Replays measured jobs through other mixes that fit the host and suggests one only when the replay
/// reproduces the current mix's waits, the saving repeats in every training week and it holds in the
/// final week that played no part in choosing it. Identical history gives identical advice.
public struct AllocationAdvisor: Sendable {
    public let rules: AllocationRules

    public init(rules: AllocationRules = AllocationRules()) {
        self.rules = rules
    }

    /// - Parameters:
    ///   - limits: Counts each pool may take; a pool with demand never drops below one, so no job starves.
    ///   - fit: The admission's judgement of a mix on the current host, such as `AllocationCapacity.fit`.
    public func advise(
        _ history: AllocationHistory,
        current: RunnerMix,
        limits: [RunnerPool: ClosedRange<Int>],
        fit: (RunnerMix) -> MixFit
    ) -> AllocationAdvice {
        guard let coverage = history.coverage else {
            return AllocationAdvice(current: current, suggestion: nil, reasons: [.noHistory], comparisons: [], assumedAlwaysAvailable: true)
        }
        var run = Run(rules: rules, history: history, current: current, coverage: coverage)
        let reasons = dataReasons(history, coverage: coverage) + (run.isDiagnostic ? [] : run.baselineReasons())
        let advice = { (reasons: [WithheldReason], suggestion: AllocationSuggestion?) in
            AllocationAdvice(
                current: current,
                suggestion: suggestion,
                reasons: reasons,
                comparisons: run.comparisons,
                assumedAlwaysAvailable: history.unavailable == nil
            )
        }
        guard reasons.isEmpty else {
            return advice(reasons, nil)
        }
        do {
            let best = try run.select(candidates(current: current, limits: limits, demand: run.demand), fit: fit)
            return advice([], try run.validate(best))
        } catch let withheld as Withheld {
            return advice([withheld.reason], nil)
        } catch {
            return advice([.noBetterMix], nil)
        }
    }
}

private struct Withheld: Error {
    let reason: WithheldReason
}

private struct PoolSlowdown {
    let pool: RunnerPool
    let slowdown: TimeInterval
    let limit: TimeInterval
}

private struct ScoredMix {
    let mix: RunnerMix
    let saved: TimeInterval
    let slowdown: PoolSlowdown?
}

/// One replay of one history: the windows, the pools with demand and every pool replay computed so far.
private struct Run {
    let rules: AllocationRules
    let current: RunnerMix
    let coverage: DateInterval
    let training: DateInterval
    let validation: DateInterval
    let demand: [RunnerPool]
    let isDiagnostic: Bool
    private(set) var comparisons: [PoolComparison] = []
    private var replays: ReplayCache

    init(rules: AllocationRules, history: AllocationHistory, current: RunnerMix, coverage: DateInterval) {
        self.rules = rules
        self.current = current
        self.coverage = coverage
        isDiagnostic = !rules.coverageIsSufficient(coverage.duration)
        // Too short a history is replayed whole and never split, so no window can end before it starts.
        let split = isDiagnostic ? coverage.end : coverage.end.addingTimeInterval(-TimeInterval(rules.validationDays) * 86_400)
        validation = DateInterval(start: split, end: coverage.end)
        training = DateInterval(start: min(split, max(coverage.start, coverage.end.addingTimeInterval(-rules.window))), end: split)
        demand = RunnerPool.allCases.filter { history.measuredJobs($0, in: coverage) > 0 }
        replays = ReplayCache(history: history, turnaround: rules.turnaround)
        if isDiagnostic {
            comparisons = RunnerPool.allCases.compactMap { comparison($0, .diagnostic, window: coverage) }
        }
    }

    /// The current mix replayed in the training weeks and the validation week, before anything is forecast.
    mutating func baselineReasons() -> [WithheldReason] {
        var reasons: [WithheldReason] = []
        let windows = [(PoolComparison.Window.training, training, rules.minimumTrainingJobs), (.validation, validation, rules.minimumValidationJobs)]
        for pool in demand {
            for (kind, window, needed) in windows {
                guard let comparison = comparison(pool, kind, window: window) else {
                    continue
                }
                comparisons.append(comparison)
                if comparison.jobs < needed {
                    reasons.append(.tooFewJobs(pool, kind, comparison.jobs, needed: needed))
                } else if !comparison.isWithinLimit {
                    reasons.append(.baselineMiss(comparison))
                }
            }
        }
        return reasons
    }

    /// Chooses from the training weeks alone; the validation week plays no part.
    mutating func select(_ candidates: [RunnerMix], fit: (RunnerMix) -> MixFit) throws -> ScoredMix {
        let fits = candidates.map { ($0, fit($0)) }
        let conditions = fits.flatMap(\.1.conditions).reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
        guard conditions.isEmpty else {
            throw Withheld(reason: .capacityUnknown(conditions))
        }
        let feasible = fits.filter(\.1.fits).map(\.0)
        guard !feasible.isEmpty else {
            throw Withheld(reason: .noAlternative)
        }
        let before = replays.totalWait(current, in: training)
        var scored: [ScoredMix] = []
        for mix in feasible {
            scored.append(ScoredMix(mix: mix, saved: before - replays.totalWait(mix, in: training), slowdown: slowdown(mix, in: training)))
        }
        let ranked = scored.sorted { AllocationAdvisor.isBetter($0.mix, $0.saved, than: $1.mix, $1.saved, current: current) }
        let best = ranked.first { $0.slowdown == nil }
        // The best saving that breaks a pool's limit explains why nothing better was offered.
        if let blocked = ranked.first(where: { $0.slowdown != nil && $0.saved > 0 }), let violation = blocked.slowdown, (best?.saved ?? 0) <= 0 {
            throw Withheld(reason: .poolLimit(blocked.mix, violation.pool, slowdown: violation.slowdown, limit: violation.limit))
        }
        guard let best, best.saved > 0 else {
            throw Withheld(reason: best?.saved == 0 ? .tie : .noBetterMix)
        }
        let needed = rules.minimumSaving(current: before, weeks: training.duration / (7 * 86_400))
        guard best.saved >= needed else {
            throw Withheld(reason: .smallSaving(best.mix, saved: best.saved, needed: needed))
        }
        return best
    }

    /// Requires the saving in every training week and again in the held-out validation week.
    mutating func validate(_ best: ScoredMix) throws -> AllocationSuggestion {
        var shares: [Double] = []
        let weekCount = rules.trainingDays / 7
        for index in 0 ..< weekCount {
            let end = training.end.addingTimeInterval(-TimeInterval(weekCount - index - 1) * 7 * 86_400)
            let week = DateInterval(start: end.addingTimeInterval(-7 * 86_400), end: end)
            let before = replays.totalWait(current, in: week)
            let saved = before - replays.totalWait(best.mix, in: week)
            guard saved > 0 else {
                throw Withheld(reason: .unstable(best.mix, week: index + 1, saved: saved))
            }
            shares.append(saved / before)
        }
        let before = replays.totalWait(current, in: validation)
        let after = replays.totalWait(best.mix, in: validation)
        let needed = rules.minimumSaving(current: before, weeks: 1)
        guard before - after >= needed else {
            throw Withheld(reason: .validationShortfall(best.mix, saved: before - after, needed: needed))
        }
        if let violation = slowdown(best.mix, in: validation) {
            throw Withheld(reason: .validationPoolLimit(best.mix, violation.pool, slowdown: violation.slowdown, limit: violation.limit))
        }
        shares.append((before - after) / before)
        return AllocationSuggestion(
            proposed: best.mix,
            trainingWindow: training,
            validationWindow: validation,
            pools: RunnerPool.allCases.map { forecast($0, proposed: best.mix) },
            currentTotalWait: before,
            proposedTotalWait: after,
            weeklySavingShares: shares
        )
    }

    private mutating func forecast(_ pool: RunnerPool, proposed: RunnerMix) -> PoolForecast {
        let now = replays[pool, current[pool]].outcomes(in: validation)
        let next = replays[pool, proposed[pool]].outcomes(in: validation)
        let comparison = comparisons.first { $0.pool == pool && $0.window == .validation }
        return PoolForecast(
            pool: pool,
            currentCount: current[pool],
            proposedCount: proposed[pool],
            observedP90: comparison?.observedP90,
            currentP90: p90(now.map(\.simulatedWait)),
            projectedP90: p90(next.map(\.simulatedWait)),
            modelError: comparison?.error,
            currentTotalWait: now.reduce(0) { $0 + $1.simulatedWait },
            projectedTotalWait: next.reduce(0) { $0 + $1.simulatedWait }
        )
    }

    private mutating func comparison(_ pool: RunnerPool, _ kind: PoolComparison.Window, window: DateInterval) -> PoolComparison? {
        let outcomes = replays[pool, current[pool]].outcomes(in: window)
        guard !outcomes.isEmpty else {
            return nil
        }
        let observed = p90(outcomes.map(\.observedWait))
        return PoolComparison(
            pool: pool,
            window: kind,
            jobs: outcomes.count,
            observedP90: observed,
            simulatedP90: p90(outcomes.map(\.simulatedWait)),
            errorLimit: observed.map(rules.baselineErrorLimit)
        )
    }

    private mutating func slowdown(_ mix: RunnerMix, in window: DateInterval) -> PoolSlowdown? {
        for pool in demand {
            guard let before = p90(replays[pool, current[pool]].outcomes(in: window).map(\.simulatedWait)),
                  let after = p90(replays[pool, mix[pool]].outcomes(in: window).map(\.simulatedWait)) else {
                continue
            }
            let limit = rules.slowdownLimit(current: before)
            if after - before > limit {
                return PoolSlowdown(pool: pool, slowdown: after - before, limit: limit)
            }
        }
        return nil
    }

    private func p90(_ waits: [TimeInterval]) -> TimeInterval? {
        AllocationRules.nearestRank(rules.percentile, of: waits)
    }
}

private extension AllocationAdvisor {
    func dataReasons(_ history: AllocationHistory, coverage: DateInterval) -> [WithheldReason] {
        var reasons: [WithheldReason] = []
        if history.report.state != .complete {
            reasons.append(.importIncomplete(history.report.state))
        }
        if !rules.coverageIsSufficient(coverage.duration) {
            reasons.append(.shortCoverage(coverage.duration, needed: rules.window - rules.coverageTolerance))
        }
        if history.unavailable == nil {
            reasons.append(.availabilityNotRecorded)
        }
        for gap in history.report.gaps {
            if case let .discontinuity(pool, count) = gap {
                reasons.append(.availabilityDiscontinuity(pool, count))
            }
        }
        let attributed = RunnerPool.allCases.reduce(0) { $0 + history.measuredJobs($1, in: coverage) }
        if history.ambiguousJobs > 0, Double(history.ambiguousJobs) > rules.maximumAmbiguousShare * Double(attributed + history.ambiguousJobs) {
            reasons.append(.ambiguousEligibility(history.ambiguousJobs, of: attributed + history.ambiguousJobs))
        }
        for pool in RunnerPool.allCases {
            let measured = history.measuredJobs(pool, in: coverage)
            let elsewhere = history.ranElsewhere[pool] ?? 0
            if elsewhere > 0, Double(elsewhere) > rules.maximumRanElsewhereShare * Double(measured) {
                reasons.append(.ranElsewhere(pool, elsewhere, of: measured))
            }
        }
        return reasons
    }

    func candidates(current: RunnerMix, limits: [RunnerPool: ClosedRange<Int>], demand: [RunnerPool]) -> [RunnerMix] {
        func range(_ pool: RunnerPool) -> ClosedRange<Int> {
            let limit = limits[pool] ?? current[pool] ... current[pool]
            let lower = max(limit.lowerBound, demand.contains(pool) ? 1 : 0)
            return lower <= limit.upperBound ? lower ... limit.upperBound : limit.upperBound ... limit.upperBound
        }
        return range(.macOS).flatMap { macOS in
            range(.linux).map { RunnerMix(macOS: macOS, linux: $0) }
        }
        .filter { $0 != current }
    }

    /// Larger saving first; on a tie fewer guests, then the smaller change, then fewer macOS guests.
    static func isBetter(_ lhs: RunnerMix, _ lhsSaved: TimeInterval, than rhs: RunnerMix, _ rhsSaved: TimeInterval, current: RunnerMix) -> Bool {
        if lhsSaved != rhsSaved {
            return lhsSaved > rhsSaved
        }
        let distance = { (mix: RunnerMix) in abs(mix.macOS - current.macOS) + abs(mix.linux - current.linux) }
        return (lhs.total, distance(lhs), lhs.macOS, lhs.linux) < (rhs.total, distance(rhs), rhs.macOS, rhs.linux)
    }
}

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
