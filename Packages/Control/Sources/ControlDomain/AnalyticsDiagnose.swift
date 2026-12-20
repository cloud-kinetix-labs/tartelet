import ControlProtocol
import Foundation
import HistoryDomain

/// `analytics diagnose`: advice from data already stored. It reads stores without loading them, so it saves, expires
/// and moves nothing, drains no hook inbox and asks no other Mac.
extension AnalyticsCommands {
    func diagnose(_ invocation: ControlInvocation, now: Date = Date()) async -> Data {
        let since = invocation.strings["--since"]?.first ?? ControlCommands.diagnoseDefaultSince
        guard let duration = TelemetryDuration.parse(since) else {
            return ControlJSON.failure(
                .usage, code: "invalidSince", message: "--since needs a duration such as 30s, 5m, 1h or 7d.", app: app
            )
        }
        let (ledger, storageProblem) = await fleet.savedLedger()
        let host = invocation.strings["--host"]?.first
        if let host, host != FleetLedger.thisMac, ledger.hosts[host] == nil, storageProblem == nil {
            let names = ([FleetLedger.thisMac] + ledger.hosts.keys.filter { $0 != FleetLedger.thisMac }.sorted()).joined(separator: ", ")
            return ControlJSON.failure(
                .usage, code: "unknownHost",
                message: "No Mac named \(host) is in the fleet store. Known names: \(names). `tartelet analytics fleet` imports the hosts file.",
                app: app
            )
        }
        let (diagnosis, problems) = await diagnosis(ledger: ledger, storageProblem: storageProblem, window: duration, host: host, now: now)
        return ControlJSON.line(ControlReply(
            app: app, result: DiagnoseProjection(
                diagnosis, since: since, host: host,
                storageProblem: problems.isEmpty ? nil : problems.joined(separator: " ")
            )
        ))
    }

    /// The advice `analytics diagnose --host local` gives at `now`. A missing or stale snapshot of this Mac is replaced, in
    /// memory only, by the one `analytics snapshot` would export, so the controller needs no `analytics fleet` between runs.
    func diagnosisForThisMac(now: Date) async -> Diagnosis {
        var (ledger, storageProblem) = await fleet.savedLedger()
        let stored = ledger.hosts[FleetLedger.thisMac]
        let importedAt = stored?.importedAt ?? stored?.lastSnapshotAt
        if stored?.snapshot == nil || importedAt.map({ now.timeIntervalSince($0) > FleetRetention.staleAfter }) ?? true {
            ledger.importSnapshot(currentSnapshot(), named: FleetLedger.thisMac, reachable: true, now: now)
        }
        return await diagnosis(
            ledger: ledger, storageProblem: storageProblem, window: JobHistoryLedger.window, host: FleetLedger.thisMac, now: now
        ).0
    }

    private func diagnosis(
        ledger: FleetLedger, storageProblem: String?, window duration: TimeInterval, host: String?, now: Date
    ) async -> (Diagnosis, [String]) {
        let reports = await hooks.savedReports()
        let jobs = await history.savedJobs()
        let problems = [storageProblem, jobs.problem, reports.problem].compactMap { $0 }
        // Stores drop records older than their retention when the app loads them; a window inside it reads the same
        // records whether or not that has happened yet.
        let window = min(duration, JobHistoryLedger.window)
        let diagnosis = FleetDiagnosis.diagnose(DiagnosisInput(
            ledger: ledger, storageProblem: storageProblem, localJobs: jobs.jobs, historyProblem: jobs.problem,
            cache: reports.ledger.cache, selective: reports.ledger.selective, hookProblem: reports.problem,
            since: now.addingTimeInterval(-window), host: host, now: now
        ))
        return (diagnosis, problems)
    }
}

struct DiagnoseProjection: Encodable {
    var since: String
    var host: JSONMetric<String>
    var window: Window
    var hosts: [Host]
    var recommendations: [Recommendation]
    var coverage: [Coverage]
    var storageProblem: JSONMetric<String>

    init(_ diagnosis: Diagnosis, since: String, host: String?, storageProblem: String?) {
        self.since = since
        self.host = JSONMetric(value: host)
        window = Window(from: JSONMetric(value: diagnosis.from), to: JSONMetric(value: diagnosis.to))
        hosts = diagnosis.hosts.map { Host(name: $0.name, status: $0.status, used: $0.used) }
        recommendations = diagnosis.recommendations.map(Recommendation.init)
        coverage = diagnosis.coverage.map(Coverage.init)
        self.storageProblem = JSONMetric(value: storageProblem)
    }
}

extension DiagnoseProjection {
    struct Window: Encodable {
        var from: JSONMetric<Date>
        var to: JSONMetric<Date>
    }

    struct Host: Encodable {
        var name: String
        var status: String
        var used: Bool
    }

    struct Target: Encodable {
        var host: JSONMetric<String>
        var pool: JSONMetric<String>
        var repository: JSONMetric<String>
        var workflow: JSONMetric<String>
        var jobName: JSONMetric<String>
        var cacheKey: JSONMetric<String>
        var hours: [Int]

        init(_ target: DiagnosisTarget) {
            host = JSONMetric(value: target.host)
            pool = JSONMetric(value: target.pool)
            repository = JSONMetric(value: target.repository)
            workflow = JSONMetric(value: target.workflow)
            jobName = JSONMetric(value: target.jobName)
            cacheKey = JSONMetric(value: target.cacheKey)
            hours = target.hours
        }
    }

    struct Evidence: Encodable {
        var metric: String
        var value: Double
    }

    struct Estimate: Encodable {
        var metric: String
        var current: Double
        var estimated: Double
        var change: Double

        init(_ estimate: DiagnosisEstimate) {
            metric = estimate.metric
            current = estimate.current
            estimated = estimate.estimated
            change = DiagnosisRounding.tenths(estimate.estimated - estimate.current)
        }
    }

    struct Value: Encodable {
        var value: DiagnosisValue?

        func encode(to encoder: Encoder) throws {
            var container = encoder.singleValueContainer()
            switch value {
            case let .number(number):
                try container.encode(number)
            case let .text(text):
                try container.encode(text)
            case nil:
                try container.encodeNil()
            }
        }
    }

    struct Change: Encodable {
        var name: String
        var from: Value
        var to: Value
    }

    struct Apply: Encodable {
        var route: String
        var host: JSONMetric<String>
        var keys: [String]
        var command: JSONMetric<String>
    }

    struct Recommendation: Encodable {
        var rank: Int
        var type: String
        var target: Target
        var summary: String
        var evidence: [Evidence]
        var confidence: Double
        var estimatedQueueWaitChange: JSONMetric<Estimate>
        var estimatedUtilizationChange: JSONMetric<Estimate>
        var estimatedSavedSeconds: JSONMetric<Double>
        var changes: [Change]
        var apply: Apply

        init(_ recommendation: DiagnosisRecommendation) {
            rank = recommendation.rank
            type = recommendation.kind.rawValue
            target = Target(recommendation.target)
            summary = recommendation.summary
            evidence = recommendation.evidence.map { Evidence(metric: $0.metric, value: $0.value) }
            confidence = recommendation.confidence
            estimatedQueueWaitChange = JSONMetric(value: recommendation.queueWait.map(Estimate.init))
            estimatedUtilizationChange = JSONMetric(value: recommendation.utilization.map(Estimate.init))
            estimatedSavedSeconds = JSONMetric(value: recommendation.savedSeconds)
            changes = recommendation.changes.map { Change(name: $0.name, from: Value(value: $0.from), to: Value(value: $0.to)) }
            apply = Apply(
                route: recommendation.apply.route.rawValue,
                host: JSONMetric(value: recommendation.apply.host),
                keys: recommendation.apply.keys,
                command: JSONMetric(value: recommendation.apply.command)
            )
        }
    }

    struct Coverage: Encodable {
        var type: String
        var status: String
        var reason: JSONMetric<String>
        var detail: String

        init(_ coverage: DiagnosisCoverage) {
            type = coverage.kind.rawValue
            detail = coverage.detail
            switch coverage.status {
            case .recommended:
                status = "recommended"
                reason = JSONMetric(value: nil)
            case .noFinding:
                status = "noFinding"
                reason = JSONMetric(value: nil)
            case let .withheld(why):
                status = "withheld"
                reason = JSONMetric(value: why.rawValue)
            }
        }
    }
}

enum DiagnosisRounding {
    static func tenths(_ value: Double) -> Double {
        (value * 10).rounded() / 10 + 0
    }
}
