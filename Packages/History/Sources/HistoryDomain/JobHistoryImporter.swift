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

    public func importJobs(
        into ledger: inout JobHistoryLedger,
        runnerScope: GitHubRunnerScope,
        routing: [PoolRouting],
        now: Date
    ) async {
        ledger.apply(await fetch(after: ledger, runnerScope: runnerScope, routing: routing, now: now))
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
                    jobs += runJobs.compactMap { JobRecord(job: $0, repository: repository, routing: routing) }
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
            runnerName: job.runnerName
        )
    }
}
