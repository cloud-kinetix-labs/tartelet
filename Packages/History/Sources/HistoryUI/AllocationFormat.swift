import Foundation
import HistoryDomain
import VirtualMachineDomain

enum AllocationFormat {
    static func wait(_ seconds: TimeInterval?) -> String {
        guard let seconds, seconds.isFinite else {
            return seconds == nil ? "—" : "never"
        }
        return HistoryFormat.wait(seconds)
    }

    static func gib(_ bytes: UInt64) -> String {
        "\(bytes >> 30) GiB"
    }

    static func percent(_ share: Double) -> String {
        "\(Int((share * 100).rounded()))%"
    }

    static func summary(_ suggestion: AllocationSuggestion) -> String {
        let range = suggestion.savingRange
        let hours = String(format: "%.1f", -suggestion.totalWaitChange / 3_600)
        let spread = percent(range.lowerBound) == percent(range.upperBound)
            ? "\(percent(range.lowerBound)) in each of four weeks"
            : "\(percent(range.lowerBound))–\(percent(range.upperBound)) across four weeks"
        return "Total wait in the validation week falls by \(hours) h. Weekly savings: \(spread)."
    }

    static func windows(_ suggestion: AllocationSuggestion) -> String {
        let format = Date.FormatStyle(date: .abbreviated, time: .omitted)
        let training = "\(suggestion.trainingWindow.start.formatted(format))–\(suggestion.trainingWindow.end.formatted(format))"
        let validation = "\(suggestion.validationWindow.start.formatted(format))–\(suggestion.validationWindow.end.formatted(format))"
        return "Chosen from \(training); checked against \(validation), a week it never saw. Model miss in that week: "
            + suggestion.pools.map { "\($0.pool.title) \(HistoryFormat.wait($0.modelError))" }.joined(separator: ", ") + "."
    }

    static func reason(_ reason: WithheldReason) -> String {
        switch reason {
        case .noHistory:
            "No complete job history to replay yet."
        case .importIncomplete:
            "The last import did not read every repository completely."
        case let .shortCoverage(duration, needed):
            "History covers \(HistoryFormat.span(duration)); a replay needs \(HistoryFormat.span(needed))."
        case .availabilityNotRecorded:
            "Runner availability was not recorded for the whole period."
        case let .availabilityDiscontinuity(pool, count):
            "\(pool.title) availability is unknown for \(count) period\(count == 1 ? "" : "s") after an unexpected quit."
        case let .ambiguousEligibility(count, total):
            "\(count) of \(total) jobs fit both pools and cannot be replayed."
        case let .ranElsewhere(pool, count, total):
            "Other runners took \(count) of \(total) \(pool.title) jobs; their capacity is unknown."
        case let .tooFewJobs(pool, window, count, needed):
            "\(pool.title) has \(count) jobs in the \(window.rawValue) window; at least \(needed) are needed."
        case let .baselineMiss(comparison):
            "\(comparison.pool.title) replay misses the observed 90th percentile by \(wait(comparison.error)) "
                + "in the \(comparison.window.rawValue) window; up to \(HistoryFormat.wait(comparison.errorLimit)) is allowed."
        case let .capacityUnknown(conditions):
            "Host capacity cannot be judged now: \(conditions.joined(separator: "; "))."
        case .noAlternative:
            "No other mix fits this host."
        case .tie:
            "No other mix saves any wait; a tie keeps the current counts."
        case .noBetterMix:
            "No other mix that fits saves wait time."
        case let .poolLimit(mix, pool, slowdown, limit):
            "\(mix) would slow \(pool.title) by \(HistoryFormat.wait(slowdown)), beyond the \(HistoryFormat.wait(limit)) allowed."
        case let .smallSaving(mix, saved, needed):
            "\(mix) saves \(HistoryFormat.wait(saved)) of wait, below the \(HistoryFormat.wait(needed)) needed."
        case let .unstable(mix, week, _):
            "\(mix) saves nothing in training week \(week), so the gain does not repeat."
        case let .validationShortfall(mix, saved, needed):
            "\(mix) saves \(wait(max(0, saved))) in the held-out week, below the \(HistoryFormat.wait(needed)) needed."
        case let .validationPoolLimit(mix, pool, slowdown, limit):
            "In the held-out week \(mix) slows \(pool.title) by \(HistoryFormat.wait(slowdown)), beyond \(HistoryFormat.wait(limit))."
        }
    }
}
