import Foundation
import GitHubDomain
@testable import HistoryDomain
import VirtualMachineDomain

let routing = [
    PoolRouting(pool: .macOS, labels: ["mac-label"], runnerNamePrefix: "mac-template-"),
    PoolRouting(pool: .linux, labels: ["linux-label-a", "linux-label-b"], runnerNamePrefix: "linux-template-")
]

func date(_ string: String) -> Date {
    ISO8601DateFormatter().date(from: string)!
}

func job(
    _ id: Int,
    run: Int = 1,
    attempt: Int = 1,
    status: String = "completed",
    conclusion: String? = "success",
    created: String,
    started: String? = nil,
    completed: String? = nil,
    labels: [String] = ["linux-label-a"],
    runner: String? = "worker 1",
    name: String? = nil,
    steps: [GitHubWorkflowStep] = []
) -> GitHubWorkflowJob {
    GitHubWorkflowJob(
        id: id,
        runID: run,
        runAttempt: attempt,
        workflowName: "CI",
        status: status,
        conclusion: conclusion,
        createdAt: date(created),
        startedAt: started.map(date),
        completedAt: completed.map(date),
        labels: labels,
        runnerName: runner,
        name: name,
        steps: steps
    )
}

/// Serves repositories, runs and jobs from memory, one page of `pageSize` at a time.
final class FakeHistoryClient: GitHubJobHistoryClient, @unchecked Sendable {
    var tokenError: Error?
    var repositories: [String] = ["example-org/app"]
    /// Jobs by repository and run.
    var runs: [String: [Int: [GitHubWorkflowJob]]] = [:]
    /// Runs GitHub claims exist beyond those it returns, as when its 1,000-result search limit applies.
    var hiddenRuns: [String: Int] = [:]
    var repositoryErrors: [String: Error] = [:]
    /// Failures still to return for a run's jobs page, keyed by "repository#run#page".
    var jobPageFailures: [String: Int] = [:]
    var pageSize = 2
    /// Artifacts by "repository#runID".
    var artifacts: [String: [GitHubRunArtifact]] = [:]
    /// Zip bytes by artifact ID.
    var artifactZips: [Int: Data] = [:]
    private(set) var runQueries: [String: Date] = [:]
    private(set) var downloadedArtifacts: [Int] = []

    func getHistoryAccessToken(runnerScope: GitHubRunnerScope) async throws -> GitHubAppAccessToken {
        if let tokenError {
            throw tokenError
        }
        return GitHubAppAccessToken("history")
    }

    func getRepositories(with token: GitHubAppAccessToken, runnerScope: GitHubRunnerScope, page: Int) async throws -> GitHubPage<String> {
        GitHubPage(items: slice(repositories, page: page), totalCount: repositories.count)
    }

    func getWorkflowRunIDs(with token: GitHubAppAccessToken, repository: String, createdSince: Date, page: Int) async throws -> GitHubPage<Int> {
        if let error = repositoryErrors[repository] {
            throw error
        }
        runQueries[repository] = createdSince
        let ids = (runs[repository] ?? [:])
            .filter { $0.value.contains { $0.createdAt >= createdSince } }
            .keys.sorted(by: >)
        return GitHubPage(items: slice(ids, page: page), totalCount: ids.count + (hiddenRuns[repository] ?? 0))
    }

    func getJobs(with token: GitHubAppAccessToken, repository: String, runID: Int, page: Int) async throws -> GitHubPage<GitHubWorkflowJob> {
        let key = "\(repository)#\(runID)#\(page)"
        if let remaining = jobPageFailures[key], remaining > 0 {
            jobPageFailures[key] = remaining - 1
            throw URLError(.networkConnectionLost)
        }
        let jobs = runs[repository]?[runID] ?? []
        return GitHubPage(items: slice(jobs, page: page), totalCount: jobs.count)
    }

    func getRunArtifacts(
        with token: GitHubAppAccessToken, repository: String, runID: Int, page: Int
    ) async throws -> GitHubPage<GitHubRunArtifact> {
        let items = artifacts["\(repository)#\(runID)"] ?? []
        return GitHubPage(items: slice(items, page: page), totalCount: items.count)
    }

    func downloadArtifact(with token: GitHubAppAccessToken, repository: String, artifactID: Int) async throws -> Data {
        downloadedArtifacts.append(artifactID)
        return artifactZips[artifactID] ?? Data()
    }

    private func slice<T>(_ items: [T], page: Int) -> [T] {
        Array(items.dropFirst((page - 1) * pageSize).prefix(pageSize))
    }
}

struct SampleFixture: Decodable {
    struct Run: Decodable {
        let id: Int
        let jobs: [Job]
    }

    struct Job: Decodable {
        let id: Int
        let run_id: Int
        let run_attempt: Int
        let status: String
        let conclusion: String?
        let created_at: String
        let started_at: String?
        let completed_at: String?
        let labels: [String]
        let runner_name: String?
    }

    let repository: String
    let importedAt: String
    let runs: [Run]

    static func load() throws -> Self {
        let url = Bundle.module.url(forResource: "anonymized-sample", withExtension: "json", subdirectory: "Fixtures")!
        return try JSONDecoder().decode(Self.self, from: Data(contentsOf: url))
    }

    var jobsByRun: [Int: [GitHubWorkflowJob]] {
        Dictionary(uniqueKeysWithValues: runs.map { run in
            (run.id, run.jobs.map { sample in
                job(
                    sample.id,
                    run: sample.run_id,
                    attempt: sample.run_attempt,
                    status: sample.status,
                    conclusion: sample.conclusion,
                    created: sample.created_at,
                    started: sample.started_at,
                    completed: sample.completed_at,
                    labels: sample.labels,
                    runner: sample.runner_name
                )
            })
        })
    }
}

func lifecycle(_ kind: VirtualMachineLifecycleEvent.Kind, _ pool: RunnerPool, _ at: String, slot: String? = nil) -> LifecycleRecord {
    LifecycleRecord(
        date: date(at),
        pool: pool,
        event: VirtualMachineLifecycleEvent(kind: kind, slot: slot, template: "\(pool.rawValue)-template")
    )
}

extension JobHistoryImporter {
    func importJobs(into ledger: inout JobHistoryLedger, runnerScope: GitHubRunnerScope, routing: [PoolRouting], now: Date) async {
        ledger.apply(await fetch(after: ledger, runnerScope: runnerScope, routing: routing, now: now))
    }
}

extension JobHistoryReport {
    subscript(pool: RunnerPool) -> PoolHistory {
        pools.first { $0.pool == pool } ?? PoolHistory(pool: pool, jobs: [])
    }
}
