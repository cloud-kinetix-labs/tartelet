import ControlProtocol
import Foundation
import HistoryDomain
import SettingsDomain
import VirtualMachineDomain

/// `analytics job`, `analytics host`, `analytics steps`, `analytics tests`, `analytics cache`,
/// `analytics selective` and `analytics snapshot` read stored data. `analytics report` stores one hook report.
/// `analytics fleet` imports local-network snapshots into the fleet store.
@MainActor
struct AnalyticsCommands<Store: SettingsStore> {
    let app: ControlAppInfo
    let history: JobHistory
    let telemetry: ResourceTelemetry
    let hooks: HookTelemetry
    let settings: Store
    /// Read on every use: Tart home can change while the app runs, and guests write where the current one points.
    let inbox: () -> URL
    let fleet: FleetRepository
    let fleetSource: FleetSnapshotSource
    let hostID: String
    /// The most VMs each pool may run on this Mac, as `settings set <pool>.count` allows.
    let poolMaxima: [RunnerPool: Int]

    func handle(_ invocation: ControlInvocation, input: Data = Data()) async -> Data {
        await history.load()
        await telemetry.load()
        await hooks.load()
        hooks.expire()
        switch invocation.command.words {
        case ["analytics", "job"]:
            return job(invocation)
        case ["analytics", "host"]:
            return host(invocation)
        case ["analytics", "steps"]:
            return steps(invocation)
        case ["analytics", "tests"]:
            return tests(invocation)
        case ["analytics", "report"]:
            await ingestInbox()
            return await report(input)
        case ["analytics", "cache"]:
            return cache(invocation)
        case ["analytics", "selective"]:
            return selective()
        case ["analytics", "snapshot"]:
            return snapshot()
        case ["analytics", "fleet"]:
            return await fleetReport(invocation)
        default:
            return ControlJSON.failure(.usage, code: "usage", message: "\(invocation.command.name) is not answered by this app", app: app)
        }
    }

    /// Collects JSON reports dropped on the cache share. Never runs a file and never writes outside the analytics store.
    func ingestPending() async {
        await history.load()
        await hooks.load()
        hooks.expire()
        await ingestInbox()
    }
}

private extension AnalyticsCommands {
    func job(_ invocation: ControlInvocation) -> Data {
        let raw = invocation.arguments[0]
        guard let jobID = Int(raw) else {
            return ControlJSON.failure(.usage, code: "usage", message: "analytics job needs a numeric JOB. Usage: tartelet analytics job <JOB>", app: app)
        }
        guard let record = history.job(id: jobID) else {
            return ControlJSON.failure(.usage, code: "notFound", message: "No stored job has ID \(jobID).", app: app)
        }
        let samples = telemetry.samples(for: record)
        guard !samples.isEmpty else {
            return ControlJSON.failure(
                .refused, code: "noSamples",
                message: "Job \(jobID) is stored, but no resource samples were recorded for it.",
                app: app
            )
        }
        let summary = TelemetryAnalytics.job(record, samples: samples, includeSeries: invocation.switches.contains("--series"))
        return reply(JobAnalyticsProjection(summary, includeSeries: invocation.switches.contains("--series")))
    }

    func host(_ invocation: ControlInvocation) -> Data {
        let since = invocation.strings["--since"]?.first ?? "1h"
        guard let duration = TelemetryDuration.parse(since) else {
            return ControlJSON.failure(
                .usage, code: "invalidSince",
                message: "--since needs a duration such as 30s, 5m, 1h or 7d.",
                app: app
            )
        }
        let end = Date()
        let start = end.addingTimeInterval(-duration)
        let samples = telemetry.hostSamples(since: start, until: end)
        let summary = TelemetryAnalytics.host(samples: samples, host: telemetry.host, since: since)
        return reply(HostAnalyticsProjection(summary))
    }

    func steps(_ invocation: ControlInvocation) -> Data {
        guard let filter = filter(invocation) else {
            return invalidSince()
        }
        return reply(StepAnalyticsProjection(JobHistoryAnalytics.steps(in: history.historyLedger, filter: filter), invocation: invocation))
    }

    func tests(_ invocation: ControlInvocation) -> Data {
        guard let filter = filter(invocation) else {
            return invalidSince()
        }
        return reply(TestAnalyticsProjection(JobHistoryAnalytics.tests(in: history.historyLedger, filter: filter), invocation: invocation))
    }

    func report(_ input: Data) async -> Data {
        switch HookReportParser.parse(input, recordedAt: Date()) {
        case let .failure(.malformed(message)):
            return ControlJSON.failure(.usage, code: "malformedReport", message: message, app: app)
        case let .success(parsed):
            return await accept(parsed)
        }
    }

    func cache(_ invocation: ControlInvocation) -> Data {
        var since: Date?
        if let raw = invocation.strings["--since"]?.first {
            guard let duration = TelemetryDuration.parse(raw) else {
                return invalidSince()
            }
            since = Date().addingTimeInterval(-duration)
        }
        let summary = HookAnalytics.cache(
            reports: hooks.stored.cache,
            jobs: history.recordedJobs,
            repository: invocation.strings["--repo"]?.first,
            since: since
        )
        return reply(CacheAnalyticsProjection(summary, invocation: invocation))
    }

    func selective() -> Data {
        reply(SelectiveAnalyticsProjection(HookAnalytics.selective(reports: hooks.stored.selective, jobs: history.recordedJobs)))
    }

    func accept(_ parsed: ParsedHookReport) async -> Data {
        let identity = identity(of: parsed)
        let job = storedJob(for: identity)
        guard jobMatches(identity, job: job),
              HookOptIn.accepts(repository: identity.repository, template: identity.template, job: job, store: settings) else {
            return reply(HookReportProjection(
                accepted: false, stored: false, reason: "hooksDisabled",
                kind: identity.kind, repository: identity.repository, jobID: identity.jobID
            ))
        }
        hooks.record(parsed)
        await hooks.flush()
        let saved = !hooks.lastSaveFailed
        return reply(HookReportProjection(
            accepted: true, stored: saved, reason: saved ? nil : "saveFailed",
            kind: identity.kind, repository: identity.repository, jobID: identity.jobID
        ))
    }

    func ingestInbox() async {
        guard HookOptIn.isEnabled(store: settings) else {
            return
        }
        var accepted: [ParsedHookReport] = []
        HookInbox.drain(inbox()) { data in
            guard case let .success(parsed) = HookReportParser.parse(data, recordedAt: Date()) else {
                return
            }
            let identity = identity(of: parsed)
            let job = storedJob(for: identity)
            if jobMatches(identity, job: job),
               HookOptIn.accepts(repository: identity.repository, template: identity.template, job: job, store: settings) {
                accepted.append(parsed)
            }
        }
        // Inbox files are already deleted, so a failed save keeps the reports in memory for the next persist.
        hooks.record(accepted)
        await hooks.flush()
    }

    func storedJob(for identity: HookIdentity) -> JobRecord? {
        let sameID = history.recordedJobs.filter { $0.jobID == identity.jobID }
        return sameID.first { $0.repository == identity.repository } ?? sameID.first
    }

    /// A stored job keeps a report from counting toward a different repository than the one that ran it.
    func jobMatches(_ identity: HookIdentity, job: JobRecord?) -> Bool {
        guard let job else {
            return true
        }
        return job.repository == identity.repository
    }

    func identity(of parsed: ParsedHookReport) -> HookIdentity {
        switch parsed {
        case let .cache(record):
            HookIdentity(kind: "cache", repository: record.repository, jobID: record.jobID, template: record.template)
        case let .selective(record):
            HookIdentity(kind: "selective", repository: record.repository, jobID: record.jobID, template: record.template)
        }
    }

    func filter(_ invocation: ControlInvocation) -> AnalyticsFilter? {
        var since: Date?
        if let raw = invocation.strings["--since"]?.first {
            guard let duration = TelemetryDuration.parse(raw) else {
                return nil
            }
            since = Date().addingTimeInterval(-duration)
        }
        return AnalyticsFilter(
            repository: invocation.strings["--repo"]?.first,
            workflow: invocation.strings["--workflow"]?.first,
            jobName: invocation.strings["--job-name"]?.first,
            since: since
        )
    }

    func invalidSince() -> Data {
        ControlJSON.failure(
            .usage, code: "invalidSince",
            message: "--since needs a duration such as 30s, 5m, 1h or 7d.",
            app: app
        )
    }

    func snapshot() -> Data {
        reply(SnapshotProjection(currentSnapshot()))
    }

    func fleetReport(_ invocation: ControlInvocation) async -> Data {
        let groupBy: [String]
        do {
            groupBy = try FleetAnalytics.parseGroupBy(invocation.strings["--group-by"]?.first)
        } catch {
            return ControlJSON.failure(
                .usage, code: "invalidGroupBy",
                message: "--group-by takes repo, workflow, job-name, runner-label, host and hour, comma-separated.",
                app: app
            )
        }
        await fleet.load()
        defer { fleet.acknowledgeStorageProblem() }
        switch await fleetSource.configuredHosts() {
        case let .failure(.hostsFile(message)):
            return ControlJSON.failure(.usage, code: "hostsFile", message: message, app: app)
        case let .failure(other):
            return ControlJSON.failure(.internalError, code: "internal", message: "\(other)", app: app)
        case let .success(hosts):
            await importHosts(hosts, local: currentSnapshot())
        }
        let report = FleetAnalytics.report(ledger: fleet.snapshot(), groupBy: groupBy, now: Date())
        return reply(FleetProjection(report, storageProblem: fleet.storageProblem))
    }

    /// Asks every listed Mac at once, then keeps exactly the listed ones. A listed name that answers as this Mac is dropped.
    func importHosts(_ hosts: [FleetHost], local: AnalyticsSnapshot) async {
        let source = fleetSource
        let answers = await withTaskGroup(of: (Int, FleetFetch).self) { group in
            for (index, host) in hosts.enumerated() {
                group.addTask { (index, await source.fetchSnapshot(from: host)) }
            }
            var collected: [(Int, FleetFetch)] = []
            for await answer in group {
                collected.append(answer)
            }
            return collected.sorted { $0.0 < $1.0 }.map { (host: hosts[$0.0], fetch: $0.1) }
        }
        let others = answers.filter { answer in
            if case let .snapshot(snapshot) = answer.fetch {
                return !Self.isThisMac(snapshot, local: local)
            }
            return true
        }
        await fleet.apply { ledger, now in
            ledger.importSnapshot(local, named: FleetLedger.thisMac, reachable: true, now: now)
            ledger.retainHosts(named: Set(others.map(\.host.name) + [FleetLedger.thisMac]))
            for (host, fetch) in others {
                switch fetch {
                case let .snapshot(snapshot):
                    ledger.importSnapshot(snapshot, named: host.name, reachable: true, now: now)
                case .nonLocal:
                    ledger.markNonLocal(host.name)
                case .unreachable, .hostsFile:
                    ledger.markUnreachable(host.name)
                }
            }
        }
    }

    /// Two Macs can share a localized name. Prefer the stable identifier when both snapshots have one.
    static func isThisMac(_ snapshot: AnalyticsSnapshot, local: AnalyticsSnapshot) -> Bool {
        if let remote = snapshot.hostID, let mine = local.hostID {
            return remote == mine
        }
        return snapshot.host == local.host
    }

    func reply(_ result: some Encodable) -> Data {
        ControlJSON.line(ControlReply(app: app, result: result))
    }
}

/// Encodes a missing metric as JSON null, never as zero.
struct JSONMetric<Value: Encodable>: Encodable {
    var value: Value?

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        if let value {
            try container.encode(value)
        } else {
            try container.encodeNil()
        }
    }
}

struct PercentileProjection: Encodable {
    var p50: JSONMetric<Double>
    var p90: JSONMetric<Double>
    var p95: JSONMetric<Double>
    var p99: JSONMetric<Double>

    init(_ percentiles: TelemetryAnalytics.Percentiles) {
        p50 = JSONMetric(value: percentiles.p50)
        p90 = JSONMetric(value: percentiles.p90)
        p95 = JSONMetric(value: percentiles.p95)
        p99 = JSONMetric(value: percentiles.p99)
    }
}

struct JobAnalyticsProjection: Encodable {
    struct Event: Encodable {
        var timestamp: Date
        var detail: String
    }

    struct VMSpec: Encodable {
        var vcpus: JSONMetric<Int>
        var memoryBytes: JSONMetric<UInt64>
    }

    struct Sample: Encodable {
        var timestamp: Date
        var cpuPercent: JSONMetric<Double>
        var memoryUsedBytes: JSONMetric<UInt64>
        var swapUsedBytes: JSONMetric<UInt64>
        var diskReadBytes: JSONMetric<UInt64>
        var diskWriteBytes: JSONMetric<UInt64>
        var networkRxBytes: JSONMetric<UInt64>
        var networkTxBytes: JSONMetric<UInt64>
        var outOfMemory: Bool
        var vcpus: JSONMetric<Int>
        var memoryBytes: JSONMetric<UInt64>

        init(_ sample: JobTelemetrySample) {
            timestamp = sample.date
            cpuPercent = JSONMetric(value: sample.cpuPercent)
            memoryUsedBytes = JSONMetric(value: sample.memoryUsedBytes)
            swapUsedBytes = JSONMetric(value: sample.swapUsedBytes)
            diskReadBytes = JSONMetric(value: sample.diskReadBytes)
            diskWriteBytes = JSONMetric(value: sample.diskWriteBytes)
            networkRxBytes = JSONMetric(value: sample.networkRxBytes)
            networkTxBytes = JSONMetric(value: sample.networkTxBytes)
            outOfMemory = sample.outOfMemory
            vcpus = JSONMetric(value: sample.vcpus)
            memoryBytes = JSONMetric(value: sample.memoryBytes)
        }
    }

    var jobID: Int
    var host: String
    var pool: JSONMetric<String>
    var runner: JSONMetric<String>
    var sampleCount: Int
    var coverage: JSONMetric<Double>
    var intervalSeconds: Double
    var cpu: PercentileProjection
    var peakMemoryBytes: JSONMetric<UInt64>
    var diskReadBytes: JSONMetric<UInt64>
    var diskWriteBytes: JSONMetric<UInt64>
    var networkRxBytes: JSONMetric<UInt64>
    var networkTxBytes: JSONMetric<UInt64>
    var outOfMemoryEvents: [Event]
    var vm: VMSpec
    var series: [Sample]?

    init(_ summary: TelemetryAnalytics.JobSummary, includeSeries: Bool) {
        jobID = summary.jobID
        host = summary.host
        pool = JSONMetric(value: summary.pool)
        runner = JSONMetric(value: summary.runner)
        sampleCount = summary.sampleCount
        coverage = JSONMetric(value: summary.coverage)
        intervalSeconds = summary.intervalSeconds
        cpu = PercentileProjection(summary.cpu)
        peakMemoryBytes = JSONMetric(value: summary.peakMemoryBytes)
        diskReadBytes = JSONMetric(value: summary.diskReadBytes)
        diskWriteBytes = JSONMetric(value: summary.diskWriteBytes)
        networkRxBytes = JSONMetric(value: summary.networkRxBytes)
        networkTxBytes = JSONMetric(value: summary.networkTxBytes)
        outOfMemoryEvents = summary.outOfMemoryEvents.map { Event(timestamp: $0.timestamp, detail: $0.detail) }
        vm = VMSpec(vcpus: JSONMetric(value: summary.vcpus), memoryBytes: JSONMetric(value: summary.memoryBytes))
        series = includeSeries ? summary.series.map(Sample.init) : nil
    }
}

struct HostAnalyticsProjection: Encodable {
    struct Sample: Encodable {
        var timestamp: Date
        var utilization: JSONMetric<Double>
        var idle: JSONMetric<Double>
        var queueDepth: JSONMetric<Int>
        var jobRunning: Bool

        init(_ sample: HostTelemetrySample) {
            timestamp = sample.date
            utilization = JSONMetric(value: sample.utilizationPercent)
            idle = JSONMetric(value: sample.idlePercent)
            queueDepth = JSONMetric(value: sample.queueDepth)
            jobRunning = sample.jobRunning
        }
    }

    var host: String
    var since: String
    var intervalSeconds: Double
    var retentionSeconds: Double
    var sampleCount: Int
    var utilization: PercentileProjection
    var idleSeconds: JSONMetric<Double>
    var queueDepth: PercentileProjection
    var series: [Sample]

    init(_ summary: TelemetryAnalytics.HostSummary) {
        host = summary.host
        since = summary.since
        intervalSeconds = summary.intervalSeconds
        retentionSeconds = summary.retentionSeconds
        sampleCount = summary.sampleCount
        utilization = PercentileProjection(summary.utilization)
        idleSeconds = JSONMetric(value: summary.idleSeconds)
        queueDepth = PercentileProjection(summary.queueDepth)
        series = summary.series.map(Sample.init)
    }
}

struct DurationPairProjection: Encodable {
    var p50: JSONMetric<Double>
    var p90: JSONMetric<Double>

    init(_ percentiles: DurationPercentiles) {
        p50 = JSONMetric(value: percentiles.p50)
        p90 = JSONMetric(value: percentiles.p90)
    }
}

struct WaitPartSummaryProjection: Encodable {
    var totalSeconds: Double
    var p50: JSONMetric<Double>
    var p90: JSONMetric<Double>
    var unknown: Int

    init(_ summary: WaitPartSummary) {
        totalSeconds = summary.totalSeconds
        p50 = JSONMetric(value: summary.p50)
        p90 = JSONMetric(value: summary.p90)
        unknown = summary.unknown
    }
}

struct PoolWaitProjection: Encodable {
    var jobs: Int
    var upstream: WaitPartSummaryProjection
    var queue: WaitPartSummaryProjection
    var provisioning: WaitPartSummaryProjection

    init(_ summary: PoolWaitSummary) {
        jobs = summary.jobs
        upstream = WaitPartSummaryProjection(summary.upstream)
        queue = WaitPartSummaryProjection(summary.queue)
        provisioning = WaitPartSummaryProjection(summary.provisioning)
    }
}

struct AnalyticsFilterProjection: Encodable {
    var repo: JSONMetric<String>
    var workflow: JSONMetric<String>
    var jobName: JSONMetric<String>
    var since: JSONMetric<String>

    init(_ invocation: ControlInvocation) {
        repo = JSONMetric(value: invocation.strings["--repo"]?.first)
        workflow = JSONMetric(value: invocation.strings["--workflow"]?.first)
        jobName = JSONMetric(value: invocation.strings["--job-name"]?.first)
        since = JSONMetric(value: invocation.strings["--since"]?.first)
    }
}

struct StepAnalyticsProjection: Encodable {
    struct Step: Encodable {
        var name: String
        var number: Int
        var jobs: Int
        var duration: DurationPairProjection
        var shareOfJobTime: DurationPairProjection
        var slowest: Bool

        init(_ row: StepAnalyticsRow) {
            name = row.name
            number = row.number
            jobs = row.jobs
            duration = DurationPairProjection(row.duration)
            shareOfJobTime = DurationPairProjection(row.shareOfJobTime)
            slowest = row.slowest
        }
    }

    var jobs: Int
    var filters: AnalyticsFilterProjection
    var steps: [Step]
    var waits: [String: PoolWaitProjection]

    init(_ summary: StepAnalyticsSummary, invocation: ControlInvocation) {
        jobs = summary.jobs
        filters = AnalyticsFilterProjection(invocation)
        steps = summary.steps.map(Step.init)
        waits = Dictionary(uniqueKeysWithValues: summary.waits.map { ($0.pool, PoolWaitProjection($0)) })
    }
}

struct TestAnalyticsProjection: Encodable {
    struct Failure: Encodable {
        var name: String
        var failures: Int
        var jobs: Int

        init(_ row: TestFailureRow) {
            name = row.name
            failures = row.failures
            jobs = row.jobs
        }
    }

    struct Slow: Encodable {
        var name: String
        var duration: DurationPairProjection
        var runs: Int

        init(_ row: SlowTestRow) {
            name = row.name
            duration = DurationPairProjection(row.duration)
            runs = row.runs
        }
    }

    var jobs: Int
    var jobsWithTestData: Int
    var jobsWithoutTestData: Int
    var filters: AnalyticsFilterProjection
    var total: Int
    var passed: Int
    var failed: Int
    var skipped: Int
    var failures: [Failure]
    var repeatedlyFailing: [Failure]
    var slowest: [Slow]
    var waits: [String: PoolWaitProjection]

    init(_ summary: TestAnalyticsSummary, invocation: ControlInvocation) {
        jobs = summary.jobs
        jobsWithTestData = summary.jobsWithTestData
        jobsWithoutTestData = summary.jobsWithoutTestData
        filters = AnalyticsFilterProjection(invocation)
        total = summary.total
        passed = summary.passed
        failed = summary.failed
        skipped = summary.skipped
        failures = summary.failures.map(Failure.init)
        repeatedlyFailing = summary.repeatedlyFailing.map(Failure.init)
        slowest = summary.slowest.map(Slow.init)
        waits = Dictionary(uniqueKeysWithValues: summary.waits.map { ($0.pool, PoolWaitProjection($0)) })
    }
}

struct HookIdentity {
    var kind: String
    var repository: String
    var jobID: Int
    var template: String?
}

struct HookReportProjection: Encodable {
    var accepted: Bool
    var stored: Bool
    var reason: JSONMetric<String>
    var kind: JSONMetric<String>
    var repository: JSONMetric<String>
    var jobID: JSONMetric<Int>

    init(accepted: Bool, stored: Bool, reason: String?, kind: String?, repository: String?, jobID: Int?) {
        self.accepted = accepted
        self.stored = stored
        self.reason = JSONMetric(value: reason)
        self.kind = JSONMetric(value: kind)
        self.repository = JSONMetric(value: repository)
        self.jobID = JSONMetric(value: jobID)
    }
}

struct CacheFilterProjection: Encodable {
    var repo: JSONMetric<String>
    var since: JSONMetric<String>

    init(_ invocation: ControlInvocation) {
        repo = JSONMetric(value: invocation.strings["--repo"]?.first)
        since = JSONMetric(value: invocation.strings["--since"]?.first)
    }
}

struct CacheAnalyticsProjection: Encodable {
    struct Slow: Encodable {
        var repository: String
        var jobID: Int
        var setupSeconds: Double
        var hitRate: Double

        init(_ row: SlowSetupJob) {
            repository = row.repository
            jobID = row.jobID
            setupSeconds = row.setupSeconds
            hitRate = row.hitRate
        }
    }

    var reports: Int
    var hits: Int
    var partials: Int
    var misses: Int
    var hitRate: JSONMetric<Double>
    var restoreSeconds: DurationPairProjection
    var restoreTotalSeconds: Double
    var saveSeconds: DurationPairProjection
    var saveTotalSeconds: Double
    var sizeBytes: DurationPairProjection
    var sizeTotalBytes: Int
    var persistentReports: Int
    var persistentHitRate: JSONMetric<Double>
    var slowSetup: [Slow]
    var filters: CacheFilterProjection

    init(_ summary: CacheAnalyticsSummary, invocation: ControlInvocation) {
        reports = summary.reports
        hits = summary.hits
        partials = summary.partials
        misses = summary.misses
        hitRate = JSONMetric(value: summary.hitRate)
        restoreSeconds = DurationPairProjection(summary.restoreSeconds)
        restoreTotalSeconds = summary.restoreTotalSeconds
        saveSeconds = DurationPairProjection(summary.saveSeconds)
        saveTotalSeconds = summary.saveTotalSeconds
        sizeBytes = DurationPairProjection(summary.sizeBytes)
        sizeTotalBytes = summary.sizeTotalBytes
        persistentReports = summary.persistentReports
        persistentHitRate = JSONMetric(value: summary.persistentHitRate)
        slowSetup = summary.slowSetup.map(Slow.init)
        filters = CacheFilterProjection(invocation)
    }
}

struct SelectiveAnalyticsProjection: Encodable {
    struct Skipped: Encodable {
        var repository: String
        var jobID: Int
        var step: JSONMetric<Int>
        var stepName: JSONMetric<String>
        var estimatedSavedSeconds: JSONMetric<Double>

        init(_ row: SelectiveSkippedRow) {
            repository = row.repository
            jobID = row.jobID
            step = JSONMetric(value: row.step)
            stepName = JSONMetric(value: row.stepName)
            estimatedSavedSeconds = JSONMetric(value: row.estimatedSavedSeconds)
        }
    }

    struct Reduced: Encodable {
        var repository: String
        var jobID: Int
        var step: JSONMetric<Int>
        var stepName: JSONMetric<String>
        var testsRun: Int
        var testsSkipped: Int
        var estimatedSavedSeconds: JSONMetric<Double>

        init(_ row: SelectiveReducedRow) {
            repository = row.repository
            jobID = row.jobID
            step = JSONMetric(value: row.step)
            stepName = JSONMetric(value: row.stepName)
            testsRun = row.testsRun
            testsSkipped = row.testsSkipped
            estimatedSavedSeconds = JSONMetric(value: row.estimatedSavedSeconds)
        }
    }

    var skippedJobs: [Skipped]
    var reducedRuns: [Reduced]
    var testsRun: Int
    var testsSkipped: Int
    var estimatedSavedSeconds: JSONMetric<Double>
    var unknownRepositories: [String]

    init(_ summary: SelectiveAnalyticsSummary) {
        skippedJobs = summary.skippedJobs.map(Skipped.init)
        reducedRuns = summary.reducedRuns.map(Reduced.init)
        testsRun = summary.testsRun
        testsSkipped = summary.testsSkipped
        estimatedSavedSeconds = JSONMetric(value: summary.estimatedSavedSeconds)
        unknownRepositories = summary.unknownRepositories
    }
}

struct SnapshotProjection: Encodable {
    var schema: Int
    var host: String
    var hostID: String
    var exportedAt: Date
    var coverage: Coverage
    var jobs: [Job]
    var hostHours: [Hour]
    var pools: [Pool]

    struct Pool: Encodable {
        var pool: String
        var count: Int
        var maximum: JSONMetric<Int>
        var template: JSONMetric<String>
    }

    struct Coverage: Encodable {
        var from: JSONMetric<Date>
        var to: JSONMetric<Date>
        var jobCount: Int
        var hostSampleCount: Int
    }

    struct Job: Encodable {
        var host: String
        var repository: String
        var jobID: Int
        var workflow: JSONMetric<String>
        var jobName: JSONMetric<String>
        var runnerLabels: [String]
        var runnerName: JSONMetric<String>
        var pool: JSONMetric<String>
        var ranHere: Bool
        var createdAt: Date
        var startedAt: JSONMetric<Date>
        var completedAt: JSONMetric<Date>
        var queueWaitSeconds: JSONMetric<Double>
        var durationSeconds: JSONMetric<Double>
        var cpu: PercentileProjection
        var cpuPercents: [Double]
        var peakMemoryBytes: JSONMetric<UInt64>
        var diskReadBytes: JSONMetric<UInt64>
        var diskWriteBytes: JSONMetric<UInt64>
        var networkRxBytes: JSONMetric<UInt64>
        var networkTxBytes: JSONMetric<UInt64>
        var vcpus: JSONMetric<Int>
        var memoryBytes: JSONMetric<UInt64>
        var memoryPressureSamples: JSONMetric<Int>
    }

    struct Hour: Encodable {
        var host: String
        var hourStart: Date
        var hour: Int
        var utilization: JSONMetric<Double>
        var idleSeconds: JSONMetric<Double>
        var sampleCount: Int
    }

    init(_ snapshot: AnalyticsSnapshot) {
        schema = snapshot.schema
        host = snapshot.host
        hostID = snapshot.hostID ?? ""
        exportedAt = snapshot.exportedAt
        coverage = Coverage(
            from: JSONMetric(value: snapshot.coverage.from),
            to: JSONMetric(value: snapshot.coverage.to),
            jobCount: snapshot.coverage.jobCount,
            hostSampleCount: snapshot.coverage.hostSampleCount
        )
        jobs = snapshot.jobs.map { job in
            Job(
                host: job.host,
                repository: job.repository,
                jobID: job.jobID,
                workflow: JSONMetric(value: job.workflow),
                jobName: JSONMetric(value: job.jobName),
                runnerLabels: job.runnerLabels,
                runnerName: JSONMetric(value: job.runnerName),
                pool: JSONMetric(value: job.pool),
                ranHere: job.ranHere,
                createdAt: job.createdAt,
                startedAt: JSONMetric(value: job.startedAt),
                completedAt: JSONMetric(value: job.completedAt),
                queueWaitSeconds: JSONMetric(value: job.queueWaitSeconds),
                durationSeconds: JSONMetric(value: job.durationSeconds),
                cpu: PercentileProjection(job.cpu),
                cpuPercents: job.cpuPercents,
                peakMemoryBytes: JSONMetric(value: job.peakMemoryBytes),
                diskReadBytes: JSONMetric(value: job.diskReadBytes),
                diskWriteBytes: JSONMetric(value: job.diskWriteBytes),
                networkRxBytes: JSONMetric(value: job.networkRxBytes),
                networkTxBytes: JSONMetric(value: job.networkTxBytes),
                vcpus: JSONMetric(value: job.vcpus),
                memoryBytes: JSONMetric(value: job.memoryBytes),
                memoryPressureSamples: JSONMetric(value: job.memoryPressureSamples)
            )
        }
        pools = (snapshot.pools ?? []).map { pool in
            Pool(pool: pool.pool, count: pool.count, maximum: JSONMetric(value: pool.maximum), template: JSONMetric(value: pool.template))
        }
        hostHours = snapshot.hostHours.map { hour in
            Hour(
                host: hour.host,
                hourStart: hour.hourStart,
                hour: hour.hour,
                utilization: JSONMetric(value: hour.utilization),
                idleSeconds: JSONMetric(value: hour.idleSeconds),
                sampleCount: hour.sampleCount
            )
        }
    }
}

struct FleetProjection: Encodable {
    struct Host: Encodable {
        var name: String
        var host: JSONMetric<String>
        var status: String
        var lastSnapshotAt: JSONMetric<Date>
        var coverage: SnapshotProjection.Coverage?
    }

    struct Totals: Encodable {
        var jobCount: Int
        var queueWait: PercentileProjection
        var duration: PercentileProjection
        var utilization: PercentileProjection
        var idleSeconds: JSONMetric<Double>
        var cpu: PercentileProjection
        var peakMemoryBytes: JSONMetric<UInt64>
    }

    struct Group: Encodable {
        var repo: String?
        var workflow: String?
        var jobName: String?
        var runnerLabel: String?
        var host: String?
        var hour: Int?
        var jobCount: Int
        var demand: Int
        var queueWait: PercentileProjection
        var duration: PercentileProjection
        var utilization: PercentileProjection
        var idleSeconds: JSONMetric<Double>
    }

    var partial: Bool
    var staleAfterSeconds: Double
    var groupBy: [String]
    var hosts: [Host]
    var totals: Totals
    var groups: [Group]
    var storageProblem: JSONMetric<String>

    init(_ report: FleetAnalytics.Report, storageProblem: String?) {
        self.storageProblem = JSONMetric(value: storageProblem)
        partial = report.partial
        staleAfterSeconds = report.staleAfterSeconds
        groupBy = report.groupBy
        hosts = report.hosts.map { host in
            Host(
                name: host.name,
                host: JSONMetric(value: host.host),
                status: host.status,
                lastSnapshotAt: JSONMetric(value: host.lastSnapshotAt),
                coverage: host.coverage.map { coverage in
                    SnapshotProjection.Coverage(
                        from: JSONMetric(value: coverage.from),
                        to: JSONMetric(value: coverage.to),
                        jobCount: coverage.jobCount,
                        hostSampleCount: coverage.hostSampleCount
                    )
                }
            )
        }
        totals = Totals(
            jobCount: report.totals.jobCount,
            queueWait: PercentileProjection(report.totals.queueWait),
            duration: PercentileProjection(report.totals.duration),
            utilization: PercentileProjection(report.totals.utilization),
            idleSeconds: JSONMetric(value: report.totals.idleSeconds),
            cpu: PercentileProjection(report.totals.cpu),
            peakMemoryBytes: JSONMetric(value: report.totals.peakMemoryBytes)
        )
        groups = report.groups.map { group in
            Group(
                repo: group.repo,
                workflow: group.workflow,
                jobName: group.jobName,
                runnerLabel: group.runnerLabel,
                host: group.host,
                hour: group.hour,
                jobCount: group.jobCount,
                demand: group.demand,
                queueWait: PercentileProjection(group.queueWait),
                duration: PercentileProjection(group.duration),
                utilization: PercentileProjection(group.utilization),
                idleSeconds: JSONMetric(value: group.idleSeconds)
            )
        }
    }
}

extension AnalyticsCommands {
    func currentSnapshot() -> AnalyticsSnapshot {
        AnalyticsSnapshot.make(
            host: telemetry.host,
            hostID: hostID,
            jobs: history.recordedJobs,
            telemetry: telemetry.snapshot(),
            exportedAt: Date(),
            pools: RunnerPool.allCases.map { pool in
                SnapshotPool(
                    pool: pool.rawValue,
                    count: settings[pool: pool, \.numberOfVirtualMachines],
                    maximum: poolMaxima[pool],
                    template: settings[pool: pool, \.virtualMachine].templateName
                )
            }
        )
    }
}
