import Foundation
import HistoryDomain
import SwiftUI
import VirtualMachineDomain

enum HistoryFormat {
    static func title(_ state: JobHistoryReport.State) -> String {
        switch state {
        case .notImported:
            "No job history yet"
        case .permissionNotGranted:
            "GitHub app cannot read Actions"
        case .failed:
            "Last import failed"
        case .partial:
            "Partial history"
        case .complete:
            "History up to date"
        }
    }

    static func symbol(_ state: JobHistoryReport.State) -> String {
        switch state {
        case .complete:
            "checkmark.circle.fill"
        case .partial, .failed:
            "exclamationmark.triangle.fill"
        case .notImported, .permissionNotGranted:
            "clock.badge.questionmark"
        }
    }

    static func tint(_ state: JobHistoryReport.State) -> Color {
        switch state {
        case .complete:
            .green
        case .partial, .failed:
            .orange
        case .notImported, .permissionNotGranted:
            .secondary
        }
    }

    static func coverage(_ report: JobHistoryReport) -> String {
        guard let coverage = report.coverage else {
            return "Runners work without history. Import reads job timing from GitHub when you ask; nothing is fetched in the background."
        }
        let dates = DateIntervalFormatter()
        dates.dateStyle = .medium
        dates.timeStyle = .short
        let repositories = report.repositories.count == 1 ? "1 repository" : "\(report.repositories.count) repositories"
        var parts = [dates.string(from: coverage) ?? "", "\(span(coverage.duration)) of 28 days", repositories]
        if let lastImport = report.lastImport {
            parts.append("imported \(lastImport.formatted(date: .omitted, time: .shortened))")
        }
        return parts.joined(separator: " · ")
    }

    static func jobs(_ pool: PoolHistory) -> String {
        pool.ranHere == pool.jobs ? "\(pool.jobs)" : "\(pool.jobs) (\(pool.ranHere) here)"
    }

    static func hours(_ seconds: TimeInterval) -> String {
        String(format: "%.2f", seconds / 3_600)
    }

    static func wait(_ seconds: TimeInterval?) -> String {
        guard let seconds else {
            return "—"
        }
        let total = Int(seconds.rounded())
        if total < 60 {
            return "\(total)s"
        }
        if total < 3_600 {
            return "\(total / 60)m \(total % 60)s"
        }
        return "\(total / 3_600)h \(total % 3_600 / 60)m"
    }

    static func span(_ seconds: TimeInterval) -> String {
        seconds < 2 * 24 * 3_600 ? String(format: "%.1f hours", seconds / 3_600) : String(format: "%.1f days", seconds / 86_400)
    }

    static func spoken(_ pool: PoolHistory) -> String {
        let formatter = DateComponentsFormatter()
        formatter.unitsStyle = .full
        func spokenWait(_ seconds: TimeInterval?) -> String {
            seconds.flatMap { formatter.string(from: $0) } ?? "not observed"
        }
        var parts = [
            "\(pool.pool.title): \(pool.jobs) jobs, \(pool.ranHere) on this Mac",
            "\(hours(pool.runnerSeconds)) runner hours",
            "median wait \(spokenWait(pool.medianDelay))",
            "90th percentile wait \(spokenWait(pool.p90Delay))",
            "\(hours(pool.cancelledSeconds)) hours in cancelled jobs"
        ]
        parts.append(pool.availability.map { "\(hours($0.guestSeconds)) hours of guests available" } ?? "availability not recorded")
        return parts.joined(separator: ", ")
    }

    static func spokenGuests(_ pool: PoolHistory) -> String {
        guard let availability = pool.availability else {
            return "\(pool.pool.title) guests: not recorded"
        }
        let formatter = DateComponentsFormatter()
        formatter.unitsStyle = .full
        func spoken(_ seconds: TimeInterval?) -> String {
            seconds.flatMap { formatter.string(from: $0) } ?? "not observed"
        }
        return [
            "\(pool.pool.title) guests: \(availability.guestStarts) starts",
            "median provisioning \(spoken(availability.medianProvisioning))",
            "median time to a launched runner \(spoken(availability.medianReadiness))",
            "median recycle \(spoken(availability.medianRecycle))",
            "\(availability.unconfirmedLaunches) without a confirmed runner",
            "\(hours(availability.offlineSeconds)) hours not running"
        ].joined(separator: ", ")
    }

    static func bytes(_ value: UInt64) -> String {
        String(format: "%.1f GiB", Double(value) / Double(1 << 30))
    }

    /// Sampled values are lower bounds: a peak between two starts is never seen.
    static func resources(_ peaks: ResourcePeaks?) -> String {
        guard let peaks else {
            return "Resource peaks: no samples yet. They are taken only from the capacity check before each start."
        }
        let swap = peaks.swapPeakBytes.map(bytes) ?? "unread"
        let growth = RunnerPool.allCases.map { pool in
            "\(pool.title) \(peaks.cloneGrowthPeakBytes[pool].map(bytes) ?? "unmeasured")"
        }.joined(separator: ", ")
        var text = "Highest of \(peaks.samples) samples at starts, not complete peaks: pressure \(peaks.worstPressure.rawValue)"
            + " · swap \(swap) · largest clone growth \(growth)."
        if peaks.unmeasuredClones > 0 {
            text += " \(peaks.unmeasuredClones) running clone readings could not be measured."
        }
        return text
    }

    static func gap(_ gap: HistoryGap) -> String {
        switch gap {
        case .notImported:
            return "Not imported yet. Delays and runner hours appear after an import."
        case .permissionNotGranted:
            return "The GitHub app has no Actions read permission. Runners are unaffected; grant it in the app's GitHub settings to see jobs."
        case let .importFailed(reason):
            return "The last import failed: \(reason)"
        case let .repositoryNotFound(repository):
            return "\(repository) was not found and is left out."
        case let .repositoryPermission(repository):
            return "\(repository) does not allow reading Actions and is left out."
        case let .repositoryIncomplete(repository):
            return "\(repository) could not be read completely and is left out until the next import."
        case let .truncated(repository):
            return "GitHub returned only the newest runs of \(repository); older runs are missing."
        case let .shortCoverage(seconds):
            return "History covers \(span(seconds)) of the last 28 days. Figures describe that period only."
        case let .ambiguousEligibility(count):
            return "\(count) jobs could run on either pool and are counted in neither."
        case let .unfinished(count):
            return "\(count) jobs were queued or running at the last import and have no delay yet."
        case .availabilityNotRecorded:
            return "Runner availability was not recorded for this period."
        case let .availabilityRecordedSince(date):
            return "Runner availability is recorded only since \(date.formatted(date: .abbreviated, time: .shortened))."
        case let .discontinuity(pool, count):
            return "\(pool.title) restarted \(count) times without a recorded stop; those gaps count as offline."
        case let .offline(pool, seconds):
            return "\(pool.title) was not running for \(span(seconds)) of the period."
        }
    }
}
