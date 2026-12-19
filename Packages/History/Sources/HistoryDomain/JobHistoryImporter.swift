import Foundation
import GitHubDomain

/// What one on-demand import read. Applied to a ledger afterwards, so lifecycle events recorded
/// while it ran are never overwritten.
public struct JobImport: Equatable, Sendable {
    public let date: Date
    public let jobs: [JobRecord]
    /// Periods read completely, by repository.
    public let covered: [String: DateInterval]
    public let outcome: ImportOutcome

    public init(date: Date, jobs: [JobRecord], covered: [String: DateInterval], outcome: ImportOutcome) {
        self.date = date
        self.jobs = jobs
        self.covered = covered
        self.outcome = outcome
    }
}

/// Reads eligible jobs from GitHub when asked. Never polls, never requests more access than the
/// installation grants, and a failure only lowers coverage: it never touches runners.
public struct JobHistoryImporter {
    static let rereadOverlap: TimeInterval = 24 * 3_600
    private static let maximumPages = 200

    private let client: GitHubJobHistoryClient

    public init(client: GitHubJobHistoryClient) {
        self.client = client
    }

    public func fetch(
        after ledger: JobHistoryLedger,
        runnerScope: GitHubRunnerScope,
        routing: [PoolRouting],
        now: Date
    ) async -> JobImport {
        let token: GitHubAppAccessToken
        let repositories: [String]
        do {
            token = try await client.getHistoryAccessToken(runnerScope: runnerScope)
            repositories = try await allPages { page in
                try await client.getRepositories(with: token, runnerScope: runnerScope, page: page)
            }.items
        } catch {
            let outcome: ImportOutcome = error as? GitHubJobHistoryError == .permissionNotGranted
                ? .permissionNotGranted
                : .failed(error.localizedDescription)
            return JobImport(date: now, jobs: [], covered: [:], outcome: outcome)
        }
        var jobs: [JobRecord] = []
        var covered: [String: DateInterval] = [:]
        var problems: [RepositoryProblem] = []
        for repository in repositories.sorted() {
            let since = ledger.importStart(for: repository, now: now)
            var earliestCreated: Date?
            do {
                let runs = try await allPages { page in
                    try await client.getWorkflowRunIDs(with: token, repository: repository, createdSince: since, page: page)
                }
                for runID in runs.items {
                    let runJobs = try await allPages { page in
                        try await client.getJobs(with: token, repository: repository, runID: runID, page: page)
                    }.items
                    earliestCreated = ([earliestCreated].compactMap { $0 } + runJobs.map(\.createdAt)).min()
                    var recorded = runJobs.compactMap { JobRecord(job: $0, repository: repository, routing: routing) }
                    recorded = await attachTests(recorded, token: token, repository: repository, runID: runID)
                    jobs += recorded
                }
                if runs.isTruncated {
                    // GitHub returns the newest runs first, so what was read covers only its own span.
                    problems.append(RepositoryProblem(repository: repository, kind: .truncated))
                    covered[repository] = DateInterval(start: max(since, earliestCreated ?? now), end: now)
                } else {
                    covered[repository] = DateInterval(start: since, end: now)
                }
            } catch GitHubJobHistoryError.repositoryNotFound {
                problems.append(RepositoryProblem(repository: repository, kind: .notFound))
            } catch GitHubJobHistoryError.permissionNotGranted {
                problems.append(RepositoryProblem(repository: repository, kind: .permissionNotGranted))
            } catch {
                problems.append(RepositoryProblem(repository: repository, kind: .incomplete))
            }
        }
        return JobImport(date: now, jobs: jobs, covered: covered, outcome: problems.isEmpty ? .complete : .partial(problems))
    }
}

private struct Collected<Item> {
    var items: [Item] = []
    var totalCount = 0

    var isTruncated: Bool {
        items.count < totalCount
    }
}

private extension JobHistoryImporter {
    /// Reads pages until GitHub returns an empty one or everything it counted. Each page is retried
    /// once, except for a permission, missing-repository or rate-limit answer, which an immediate retry cannot change.
    func allPages<Item>(_ load: (Int) async throws -> GitHubPage<Item>) async throws -> Collected<Item> {
        var collected = Collected<Item>()
        for page in 1 ... Self.maximumPages {
            let result: GitHubPage<Item>
            do {
                result = try await load(page)
            } catch let error as GitHubJobHistoryError {
                throw error
            } catch {
                result = try await load(page)
            }
            collected.items += result.items
            collected.totalCount = result.totalCount
            if result.items.isEmpty || collected.items.count >= result.totalCount {
                break
            }
        }
        return collected
    }
}

private extension JobHistoryImporter {
    /// Downloads JUnit XML artifacts for the run and attaches a summary to matching jobs. A missing
    /// artifact, an expired one, or a download failure leaves the job marked as having no test data.
    /// Raw XML and log bodies are never kept.
    func attachTests(
        _ jobs: [JobRecord],
        token: GitHubAppAccessToken,
        repository: String,
        runID: Int
    ) async -> [JobRecord] {
        guard !jobs.isEmpty else {
            return jobs
        }
        let artifacts: [GitHubRunArtifact]
        do {
            artifacts = try await allPages { page in
                try await client.getRunArtifacts(with: token, repository: repository, runID: runID, page: page)
            }.items.filter { !$0.expired && $0.sizeInBytes > 0 && $0.sizeInBytes <= ZipArchive.maximumUncompressedBytes }
        } catch {
            return jobs
        }
        guard !artifacts.isEmpty else {
            return jobs
        }
        var reports: [(artifact: GitHubRunArtifact, tests: JobTestRecord)] = []
        for artifact in artifacts {
            guard let zip = try? await client.downloadArtifact(with: token, repository: repository, artifactID: artifact.id) else {
                continue
            }
            if let tests = junit(in: zip) {
                reports.append((artifact, tests))
            }
        }
        guard !reports.isEmpty else {
            return jobs
        }
        return jobs.map { job in
            guard let tests = match(job, in: jobs, reports: reports) else {
                return job
            }
            return JobRecord(
                repository: job.repository,
                jobID: job.jobID,
                runID: job.runID,
                runAttempt: job.runAttempt,
                workflow: job.workflow,
                pool: job.pool,
                ranHere: job.ranHere,
                status: job.status,
                conclusion: job.conclusion,
                createdAt: job.createdAt,
                startedAt: job.startedAt,
                completedAt: job.completedAt,
                runnerName: job.runnerName,
                name: job.name,
                labels: job.labels,
                steps: job.steps,
                tests: tests
            )
        }
    }

    func junit(in zip: Data) -> JobTestRecord? {
        if JUnitReport.looksLikeJUnit(zip), let parsed = JUnitReport.parse(zip) {
            return parsed
        }
        let xmls = ZipArchive.xmlFiles(in: zip).filter { JUnitReport.looksLikeJUnit($0.data) }
        let parsed = xmls.compactMap { JUnitReport.parse($0.data) }
        guard let first = parsed.first else {
            return nil
        }
        if parsed.count == 1 {
            return first
        }
        return merge(parsed)
    }

    func merge(_ reports: [JobTestRecord]) -> JobTestRecord {
        let failing = reports.flatMap(\.failing)
        let slowest = reports.flatMap(\.slowest)
            .sorted { lhs, rhs in
                if lhs.durationSeconds != rhs.durationSeconds {
                    return lhs.durationSeconds > rhs.durationSeconds
                }
                return lhs.name < rhs.name
            }
            .prefix(JUnitReport.slowestLimit)
        return JobTestRecord(
            total: reports.reduce(0) { $0 + $1.total },
            passed: reports.reduce(0) { $0 + $1.passed },
            failed: reports.reduce(0) { $0 + $1.failed },
            skipped: reports.reduce(0) { $0 + $1.skipped },
            failing: failing,
            slowest: Array(slowest)
        )
    }

    /// Prefers an artifact whose name contains the job name. A run with one eligible job takes every
    /// unmatched JUnit artifact. Otherwise an artifact created while the job ran is used when that
    /// window matches exactly one job.
    func match(
        _ job: JobRecord,
        in jobs: [JobRecord],
        reports: [(artifact: GitHubRunArtifact, tests: JobTestRecord)]
    ) -> JobTestRecord? {
        let named = reports.filter { report in
            guard let name = job.name, !name.isEmpty else {
                return false
            }
            return report.artifact.name.localizedCaseInsensitiveContains(name)
        }
        if named.count == 1 {
            return named[0].tests
        }
        if named.count > 1 {
            return merge(named.map(\.tests))
        }
        if jobs.count == 1 {
            return merge(reports.map(\.tests))
        }
        let timed = reports.filter { report in
            guard let created = report.artifact.createdAt, let started = job.startedAt else {
                return false
            }
            let end = job.completedAt ?? created
            return created >= started && created <= end.addingTimeInterval(120)
        }
        let uniquelyTimed = timed.filter { report in
            jobs.filter { other in
                guard let created = report.artifact.createdAt, let started = other.startedAt else {
                    return false
                }
                let end = other.completedAt ?? created
                return created >= started && created <= end.addingTimeInterval(120)
            }.count == 1
        }
        if uniquelyTimed.isEmpty {
            return nil
        }
        return merge(uniquelyTimed.map(\.tests))
    }
}

private extension JobRecord {
    /// Attributes a job to the pool whose runner ran it, else to the one pool whose labels fit.
    /// Jobs no pool can take are not kept.
    init?(job: GitHubWorkflowJob, repository: String, routing: [PoolRouting]) {
        let owner = job.runnerName.flatMap { name in routing.first { $0.ownsRunner(named: name) } }
        let eligible = routing.filter { $0.isEligible(labels: job.labels) }
        guard owner != nil || !eligible.isEmpty else {
            return nil
        }
        self.init(
            repository: repository,
            jobID: job.id,
            runID: job.runID,
            runAttempt: job.runAttempt,
            workflow: job.workflowName,
            pool: owner?.pool ?? (eligible.count == 1 ? eligible[0].pool : nil),
            ranHere: owner != nil,
            status: JobStatus(gitHubStatus: job.status),
            conclusion: job.conclusion,
            createdAt: job.createdAt,
            startedAt: job.startedAt,
            completedAt: job.completedAt,
            runnerName: job.runnerName,
            name: job.name,
            labels: job.labels,
            steps: job.steps.map { step in
                JobStepRecord(
                    name: step.name,
                    number: step.number,
                    status: step.status,
                    conclusion: step.conclusion,
                    startedAt: step.startedAt,
                    completedAt: step.completedAt
                )
            }
        )
    }
}
