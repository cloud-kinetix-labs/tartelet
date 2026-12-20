import Foundation

/// The kinds of advice `analytics diagnose` gives, in the order ties are broken.
public enum DiagnosisKind: String, CaseIterable, Sendable {
    case vmRightSize
    case poolRebalance
    case timeOfDayShift
    case redundantCI
    case selectiveTests
    case cacheKey
    case preinstalledTemplate

    /// Kinds whose evidence comes from the fleet store; the rest read this Mac's job history and hook reports.
    var readsFleet: Bool {
        [.vmRightSize, .poolRebalance, .timeOfDayShift].contains(self)
    }
}

public enum DiagnosisRoute: String, Sendable {
    case settingsSet = "settings set"
    case allocationApply = "allocation apply"
    case workflowPR = "workflow PR"
}

/// Why a kind gave no advice although it was asked: its data is missing, stale or too thin.
public enum DiagnosisWithheld: String, CaseIterable, Sendable {
    case noFleetData
    case fleetStoreUnreadable
    case jobHistoryUnreadable
    case hookStoreUnreadable
    case staleFleetData
    case noVMSpec
    case noPoolCounts
    case tooFewJobs
    case tooFewDays
    case noJobHistory
    case noTestData
    case noHookData
    case tooFewReports
    case localDataOnly
}

public enum DiagnosisStatus: Equatable, Sendable {
    case recommended
    /// The data was enough and nothing crossed a threshold.
    case noFinding
    case withheld(DiagnosisWithheld)
}

public struct DiagnosisCoverage: Equatable, Sendable {
    public var kind: DiagnosisKind
    public var status: DiagnosisStatus
    public var detail: String
}

public struct DiagnosisTarget: Equatable, Sendable {
    public var host: String?
    public var pool: String?
    public var repository: String?
    public var workflow: String?
    public var jobName: String?
    public var cacheKey: String?
    public var hours: [Int] = []

    var sortKey: String {
        [host, pool, repository, workflow, jobName, cacheKey].map { $0 ?? "" }.joined(separator: "\u{1}")
            + hours.map(String.init).joined(separator: ",")
    }
}

public struct DiagnosisEvidence: Equatable, Sendable {
    public var metric: String
    public var value: Double
}

/// One estimated metric, before and after the change. Absent when the model has no defensible estimate.
public struct DiagnosisEstimate: Equatable, Sendable {
    public var metric: String
    public var current: Double
    public var estimated: Double
}

public enum DiagnosisValue: Equatable, Sendable {
    case number(Double)
    case text(String)
}

public struct DiagnosisChange: Equatable, Sendable {
    public var name: String
    public var from: DiagnosisValue?
    public var to: DiagnosisValue
}

public struct DiagnosisApply: Equatable, Sendable {
    public var route: DiagnosisRoute
    /// The fleet name of the Mac the command runs on. Nil for a workflow pull request.
    public var host: String?
    /// Settings keys the command changes, each one `settings get` lists.
    public var keys: [String]
    public var command: String?
}

public struct DiagnosisRecommendation: Equatable, Sendable {
    public var rank = 0
    public var kind: DiagnosisKind
    public var target: DiagnosisTarget
    public var summary: String
    public var evidence: [DiagnosisEvidence]
    public var confidence: Double
    public var queueWait: DiagnosisEstimate?
    public var utilization: DiagnosisEstimate?
    /// Runner or queue seconds the change would have saved over the window. Nil without an estimate.
    public var savedSeconds: Double?
    public var changes: [DiagnosisChange]
    public var apply: DiagnosisApply
}

public struct DiagnosisHost: Equatable, Sendable {
    public var name: String
    public var status: String
    public var used: Bool
}

public struct Diagnosis: Equatable, Sendable {
    public var from: Date?
    public var to: Date?
    public var hosts: [DiagnosisHost]
    public var recommendations: [DiagnosisRecommendation]
    public var coverage: [DiagnosisCoverage]
}

public struct DiagnosisInput: Sendable {
    public var ledger: FleetLedger
    public var storageProblem: String?
    public var localJobs: [JobRecord]
    /// Why this Mac's saved job history could not be read.
    public var historyProblem: String?
    public var cache: [CacheHookRecord]
    public var selective: [SelectiveHookRecord]
    /// Why this Mac's saved hook reports could not be read.
    public var hookProblem: String?
    public var since: Date
    /// A fleet name: `local` or a name in the hosts file. Nil diagnoses the whole fleet.
    public var host: String?
    public var now: Date

    public init(
        ledger: FleetLedger, storageProblem: String?, localJobs: [JobRecord], historyProblem: String? = nil,
        cache: [CacheHookRecord], selective: [SelectiveHookRecord], hookProblem: String? = nil, since: Date, host: String?, now: Date
    ) {
        self.ledger = ledger
        self.storageProblem = storageProblem
        self.localJobs = localJobs
        self.historyProblem = historyProblem
        self.cache = cache
        self.selective = selective
        self.hookProblem = hookProblem
        self.since = since
        self.host = host
        self.now = now
    }
}

/// One finding or the reason there is none, for one kind.
enum DiagnosisOutcome {
    case found([DiagnosisRecommendation])
    case noFinding(String)
    case withheld(DiagnosisWithheld, String)
}

/// Turns the fleet store, job history and hook reports into ranked, advisory recommendations. Pure: it reads its input
/// and changes nothing, and the same input gives the same output.
public enum FleetDiagnosis {
    public static func diagnose(_ input: DiagnosisInput) -> Diagnosis {
        let fleet = FleetEvidence(input)
        let local = LocalEvidence(input)
        var recommendations: [DiagnosisRecommendation] = []
        var coverage: [DiagnosisCoverage] = []
        for kind in DiagnosisKind.allCases {
            let outcome = outcome(of: kind, fleet: fleet, local: local, input: input)
            switch outcome {
            case let .found(found):
                recommendations += found
                coverage.append(DiagnosisCoverage(
                    kind: kind, status: .recommended,
                    detail: "\(found.count) recommendation\(found.count == 1 ? "" : "s")."
                ))
            case let .noFinding(detail):
                coverage.append(DiagnosisCoverage(kind: kind, status: .noFinding, detail: detail))
            case let .withheld(reason, detail):
                coverage.append(DiagnosisCoverage(kind: kind, status: .withheld(reason), detail: detail))
            }
        }
        let localUsed = fleet.filter == nil || fleet.filter == FleetLedger.thisMac
        let dates = fleet.jobs.flatMap { [$0.job.createdAt, $0.job.completedAt].compactMap { $0 } }
            + (localUsed ? local.jobs : []).flatMap { [$0.createdAt, $0.completedAt].compactMap { $0 } }
        return Diagnosis(
            from: dates.min(), to: dates.max(), hosts: fleet.hosts,
            recommendations: ranked(recommendations), coverage: coverage
        )
    }

    static func outcome(
        of kind: DiagnosisKind, fleet: FleetEvidence, local: LocalEvidence, input: DiagnosisInput
    ) -> DiagnosisOutcome {
        if kind.readsFleet, let refusal = fleet.refusal {
            return refusal
        }
        if !kind.readsFleet, let host = fleet.filter, host != FleetLedger.thisMac {
            return .withheld(
                .localDataOnly,
                "Job history and hook reports are kept on each Mac; this one has only its own. Run diagnose on \(host)."
            )
        }
        switch kind {
        case .vmRightSize:
            return fleet.rightSizing()
        case .poolRebalance:
            return fleet.poolRebalance()
        case .timeOfDayShift:
            return fleet.timeOfDay()
        case .redundantCI:
            return local.redundantRuns()
        case .selectiveTests:
            return local.selectiveTests()
        case .cacheKey:
            return local.cacheKeys()
        case .preinstalledTemplate:
            return local.templates()
        }
    }

    /// Highest confidence first, then the most time saved, then a fixed order of kind and target.
    static func ranked(_ recommendations: [DiagnosisRecommendation]) -> [DiagnosisRecommendation] {
        let order = Dictionary(uniqueKeysWithValues: DiagnosisKind.allCases.enumerated().map { ($1, $0) })
        let sorted = recommendations.sorted { left, right in
            if left.confidence != right.confidence {
                return left.confidence > right.confidence
            }
            let leftSaved = left.savedSeconds ?? -1
            let rightSaved = right.savedSeconds ?? -1
            if leftSaved != rightSaved {
                return leftSaved > rightSaved
            }
            if left.kind != right.kind {
                return order[left.kind, default: 0] < order[right.kind, default: 0]
            }
            return left.target.sortKey < right.target.sortKey
        }
        return sorted.enumerated().map { index, recommendation in
            var next = recommendation
            next.rank = index + 1
            return next
        }
    }
}

/// Thresholds behind every kind. docs/analytics.md lists them; change both together.
enum DiagnosisRules {
    static let minimumGroupJobs = 10
    static let minimumPoolJobs = 20
    static let minimumHourJobs = 30
    static let minimumDays = 3
    static let minimumReports = 10
    static let minimumDuplicatePairs = 3
    static let minimumMatchedJobs = 5

    static let cpuBusy = 0.9
    static let cpuIdle = 0.4
    static let cpuTarget = 0.7
    static let memoryBusy = 0.9
    static let memoryIdle = 0.5
    static let memoryHeadroom = 1.3
    static let minimumVCPUs = 2
    static let minimumMemory: UInt64 = 4 << 30
    static let shrinkMemoryFrom: UInt64 = 8 << 30

    static let queueBusySeconds = 120.0
    static let queueQuietSeconds = 10.0
    static let idleHostUtilization = 40.0
    static let troughUtilization = 30.0
    static let peakHourJobs = 5
    static let duplicateGapSeconds = 120.0
    static let passRate = 0.9
    static let cacheMissRate = 0.5
    static let cacheHitRate = 0.8
    static let slowRestoreSeconds = 30.0

    static let timeOfDayCap = 0.6
    static let selectiveCap = 0.7
    static let redundantCap = 0.6

    /// 0.25 to 1: half from how far the sample exceeds its minimum, half from how far the signal passes its threshold.
    static func confidence(samples: Int, minimum: Int, strength: Double, cap: Double = 1) -> Double {
        let size = 0.5 + 0.5 * min(1, max(0, Double(samples - minimum) / Double(2 * minimum)))
        let signal = 0.5 + 0.5 * min(1, max(0, strength))
        return round(min(cap, size * signal), places: 2)
    }

    static func round(_ value: Double, places: Int = 3) -> Double {
        let scale = pow(10, Double(places))
        return (value * scale).rounded() / scale + 0
    }

    static func p50(_ values: [Double]) -> Double? {
        TelemetryAnalytics.nearestRank(0.5, of: values.sorted())
    }

    static func p90(_ values: [Double]) -> Double? {
        TelemetryAnalytics.nearestRank(0.9, of: values.sorted())
    }

    static func gib(_ bytes: UInt64) -> String {
        let value = Double(bytes) / Double(1 << 30)
        return value.rounded() == value ? "\(Int(value)) GiB" : String(format: "%.1f GiB", value)
    }

    static func roundUpGiB(_ bytes: Double) -> UInt64 {
        UInt64((bytes / Double(1 << 30)).rounded(.up)) << 30
    }
}
