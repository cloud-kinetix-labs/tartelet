import Foundation

/// Every threshold the advice depends on, in one place. Each is a starting value chosen to withhold rather
/// than mislead; none was fitted to real jobs.
public struct AllocationRules: Equatable, Sendable {
    /// Selection reads only the first three weeks; the final week is never used to choose.
    public var trainingDays = 21
    public var validationDays = 7
    /// Coverage may fall short of 28 days by this much, the slack of an import that just finished.
    public var coverageTolerance: TimeInterval = 3_600
    /// Time a slot spends between two jobs: cleanup of one guest and boot of the next.
    public var turnaround: TimeInterval = 60
    /// The 90th percentile is nearest-rank: the smallest wait with at least 90% of jobs at or below it.
    public var percentile = 0.9
    /// Measured jobs each pool with any demand needs, in the training weeks and in the validation week.
    public var minimumTrainingJobs = 30
    public var minimumValidationJobs = 10
    /// The replay of the current mix must land within this much of the observed 90th percentile:
    /// the larger of an absolute floor and a share of what was observed.
    public var baselineErrorFloor: TimeInterval = 120
    public var baselineErrorShare = 0.4
    /// A suggestion may make a pool's simulated 90th percentile slower by at most the larger of these.
    public var poolSlowdownFloor: TimeInterval = 60
    public var poolSlowdownShare = 0.25
    /// A useful change saves at least the larger of these from the current mix's total simulated wait,
    /// in the training weeks together and again in the validation week.
    public var minimumSavingShare = 0.1
    public var minimumSavingPerWeek: TimeInterval = 15 * 60
    /// Jobs whose labels fit both pools are in neither replay; more than this share withholds advice.
    public var maximumAmbiguousShare = 0.05
    /// Jobs another worker took; above this share the replay is not this host's queue.
    public var maximumRanElsewhereShare = 0.1

    public init() {}

    public var window: TimeInterval {
        TimeInterval(trainingDays + validationDays) * 86_400
    }

    public func coverageIsSufficient(_ duration: TimeInterval) -> Bool {
        duration >= window - coverageTolerance
    }

    public func baselineErrorLimit(observed: TimeInterval) -> TimeInterval {
        max(baselineErrorFloor, (baselineErrorShare * observed).rounded(.down))
    }

    public func slowdownLimit(current: TimeInterval) -> TimeInterval {
        max(poolSlowdownFloor, (poolSlowdownShare * current).rounded(.down))
    }

    /// The smallest saving that counts for a window of `weeks` weeks whose current total wait is `current`.
    public func minimumSaving(current: TimeInterval, weeks: Double) -> TimeInterval {
        max(minimumSavingPerWeek * weeks, minimumSavingShare * current)
    }

    public static func nearestRank(_ quantile: Double, of values: [TimeInterval]) -> TimeInterval? {
        PoolHistory.nearestRank(quantile, of: values.sorted())
    }
}
