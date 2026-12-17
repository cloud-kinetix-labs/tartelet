import Foundation
import GitHubDomain

struct IntermediateGitHubRepositories: Decodable {
    struct Repository: Decodable {
        let fullName: String

        private enum CodingKeys: String, CodingKey {
            case fullName = "full_name"
        }
    }

    let totalCount: Int
    let repositories: [Repository]

    private enum CodingKeys: String, CodingKey {
        case totalCount = "total_count"
        case repositories
    }
}

struct IntermediateGitHubWorkflowRuns: Decodable {
    struct Run: Decodable {
        let id: Int
    }

    let totalCount: Int
    let workflowRuns: [Run]

    private enum CodingKeys: String, CodingKey {
        case totalCount = "total_count"
        case workflowRuns = "workflow_runs"
    }
}

/// Decodes only the job fields history keeps; steps, logs URLs and commit details are ignored.
struct IntermediateGitHubJobs: Decodable {
    struct Job: Decodable {
        let id: Int
        let runId: Int
        let runAttempt: Int?
        let workflowName: String?
        let status: String
        let conclusion: String?
        let createdAt: String
        let startedAt: String?
        let completedAt: String?
        let labels: [String]
        let runnerName: String?

        private enum CodingKeys: String, CodingKey {
            case id
            case runId = "run_id"
            case runAttempt = "run_attempt"
            case workflowName = "workflow_name"
            case status
            case conclusion
            case createdAt = "created_at"
            case startedAt = "started_at"
            case completedAt = "completed_at"
            case labels
            case runnerName = "runner_name"
        }
    }

    let totalCount: Int
    let jobs: [Job]

    private enum CodingKeys: String, CodingKey {
        case totalCount = "total_count"
        case jobs
    }

    func page() throws -> GitHubPage<GitHubWorkflowJob> {
        let formatter = ISO8601DateFormatter()
        func date(_ string: String?) -> Date? {
            string.flatMap(formatter.date(from:))
        }
        let items = try jobs.map { job in
            guard let createdAt = date(job.createdAt) else {
                throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "Job \(job.id) has no creation date"))
            }
            return GitHubWorkflowJob(
                id: job.id,
                runID: job.runId,
                runAttempt: job.runAttempt ?? 1,
                workflowName: job.workflowName,
                status: job.status,
                conclusion: job.conclusion,
                createdAt: createdAt,
                startedAt: date(job.startedAt),
                completedAt: date(job.completedAt),
                labels: job.labels,
                runnerName: job.runnerName.flatMap { $0.isEmpty ? nil : $0 }
            )
        }
        return GitHubPage(items: items, totalCount: totalCount)
    }
}
