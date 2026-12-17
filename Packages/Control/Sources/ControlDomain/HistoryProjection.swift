import Foundation
import HistoryDomain

struct HistoryProjection: Encodable {
    struct Interval: Encodable {
        var start: Date
        var end: Date
    }

    struct Pool: Encodable {
        var jobs: Int
        var runnerSeconds: TimeInterval
        var medianDelaySeconds: TimeInterval?
        var p90DelaySeconds: TimeInterval?
        var outcomes: [String: Int]
        var cancelledAfterAssignment: Int
        var cancelledSeconds: TimeInterval
        var ranHere: Int
        var availability: Availability?
    }

    struct Availability: Encodable {
        var onlineSeconds: TimeInterval
        var offlineSeconds: TimeInterval
        var guestSeconds: TimeInterval
        var provisioningSeconds: TimeInterval
        var cleanupSeconds: TimeInterval
        var heldSeconds: TimeInterval
        var discontinuities: Int
        var guestStarts: Int
        var runnerLaunches: Int
        var unconfirmedLaunches: Int
        var cloneFailures: Int
        var deleteFailures: Int
        var medianProvisioningSeconds: TimeInterval?
        var medianReadinessSeconds: TimeInterval?
        var medianRecycleSeconds: TimeInterval?

        init(_ availability: PoolAvailability) {
            onlineSeconds = availability.onlineSeconds
            offlineSeconds = availability.offlineSeconds
            guestSeconds = availability.guestSeconds
            provisioningSeconds = availability.provisioningSeconds
            cleanupSeconds = availability.cleanupSeconds
            heldSeconds = availability.heldSeconds
            discontinuities = availability.discontinuities
            guestStarts = availability.guestStarts
            runnerLaunches = availability.runnerLaunches
            unconfirmedLaunches = availability.unconfirmedLaunches
            cloneFailures = availability.cloneFailures
            deleteFailures = availability.deleteFailures
            medianProvisioningSeconds = availability.medianProvisioning
            medianReadinessSeconds = availability.medianReadiness
            medianRecycleSeconds = availability.medianRecycle
        }
    }

    struct Gap: Encodable {
        var kind: String
        var repository: String?
        var pool: String?
        var count: Int?
        var seconds: TimeInterval?
        var since: Date?
        var detail: String?
    }

    struct Resources: Encodable {
        var samples: Int
        var first: Date
        var last: Date
        var worstPressure: String
        var swapPeakBytes: UInt64?
        var swapUnreadSamples: Int
        var cloneGrowthPeakBytes: [String: UInt64]
        var unmeasuredClones: Int
    }

    var state: String
    var stateDetail: String?
    var importing: Bool
    var storageProblem: String?
    var lastImport: Date?
    var coverage: Interval?
    var repositories: [String]
    var pools: [String: Pool]
    var gaps: [Gap]
    var resources: Resources?

    @MainActor
    init(_ history: JobHistory) {
        let report = history.report
        switch report.state {
        case .notImported:
            state = "notImported"
        case .permissionNotGranted:
            state = "permissionNotGranted"
        case let .failed(reason):
            state = "failed"
            stateDetail = reason
        case .partial:
            state = "partial"
        case .complete:
            state = "complete"
        }
        importing = history.isImporting
        storageProblem = history.storageProblem
        lastImport = report.lastImport
        coverage = report.coverage.map { Interval(start: $0.start, end: $0.end) }
        repositories = report.repositories
        pools = Dictionary(uniqueKeysWithValues: report.pools.map { pool in
            (pool.pool.rawValue, Pool(
                jobs: pool.jobs,
                runnerSeconds: pool.runnerSeconds,
                medianDelaySeconds: pool.medianDelay,
                p90DelaySeconds: pool.p90Delay,
                outcomes: Dictionary(uniqueKeysWithValues: pool.outcomes.map { ($0.key.rawValue, $0.value) }),
                cancelledAfterAssignment: pool.cancelledAfterAssignment,
                cancelledSeconds: pool.cancelledSeconds,
                ranHere: pool.ranHere,
                availability: pool.availability.map(Availability.init)
            ))
        })
        gaps = report.gaps.map(Self.gap)
        resources = report.resources.map { peaks in
            Resources(
                samples: peaks.samples,
                first: peaks.first,
                last: peaks.last,
                worstPressure: peaks.worstPressure.rawValue,
                swapPeakBytes: peaks.swapPeakBytes,
                swapUnreadSamples: peaks.swapUnreadSamples,
                cloneGrowthPeakBytes: Dictionary(uniqueKeysWithValues: peaks.cloneGrowthPeakBytes.map { ($0.key.rawValue, $0.value) }),
                unmeasuredClones: peaks.unmeasuredClones
            )
        }
    }

    private static func gap(_ gap: HistoryGap) -> Gap {
        switch gap {
        case .notImported:
            Gap(kind: "notImported")
        case .permissionNotGranted:
            Gap(kind: "permissionNotGranted")
        case let .importFailed(reason):
            Gap(kind: "importFailed", detail: reason)
        case let .repositoryNotFound(repository):
            Gap(kind: "repositoryNotFound", repository: repository)
        case let .repositoryPermission(repository):
            Gap(kind: "repositoryPermission", repository: repository)
        case let .repositoryIncomplete(repository):
            Gap(kind: "repositoryIncomplete", repository: repository)
        case let .truncated(repository):
            Gap(kind: "truncated", repository: repository)
        case let .shortCoverage(seconds):
            Gap(kind: "shortCoverage", seconds: seconds)
        case let .ambiguousEligibility(count):
            Gap(kind: "ambiguousEligibility", count: count)
        case let .unfinished(count):
            Gap(kind: "unfinished", count: count)
        case .availabilityNotRecorded:
            Gap(kind: "availabilityNotRecorded")
        case let .availabilityRecordedSince(date):
            Gap(kind: "availabilityRecordedSince", since: date)
        case let .discontinuity(pool, count):
            Gap(kind: "discontinuity", pool: pool.rawValue, count: count)
        case let .offline(pool, seconds):
            Gap(kind: "offline", pool: pool.rawValue, seconds: seconds)
        }
    }
}
