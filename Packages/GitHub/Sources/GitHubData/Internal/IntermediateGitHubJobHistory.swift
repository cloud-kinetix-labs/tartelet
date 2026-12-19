import Foundation
import GitHubDomain

struct IntermediateGitHubRepository: Decodable {
    let fullName: String

    private enum CodingKeys: String, CodingKey {
        case fullName = "full_name"
    }
}

struct IntermediateGitHubRepositories: Decodable {
    let totalCount: Int
    let repositories: [IntermediateGitHubRepository]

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

/// Decodes the job fields history keeps, including the job name and step timings. Logs URLs and
/// commit details are ignored.
struct IntermediateGitHubJob: Decodable {
    let id: Int
    let runId: Int
    let runAttempt: Int?
    let workflowName: String?
    let name: String?
    let status: String
    let conclusion: String?
    let createdAt: String
    let startedAt: String?
    let completedAt: String?
    let labels: [String]
    let runnerName: String?
    let steps: [IntermediateGitHubStep]?

    private enum CodingKeys: String, CodingKey {
        case id
        case runId = "run_id"
        case runAttempt = "run_attempt"
        case workflowName = "workflow_name"
        case name
        case status
        case conclusion
        case createdAt = "created_at"
        case startedAt = "started_at"
        case completedAt = "completed_at"
        case labels
        case runnerName = "runner_name"
        case steps
    }
}

struct IntermediateGitHubStep: Decodable {
    let name: String
    let status: String
    let conclusion: String?
    let number: Int
    let startedAt: String?
    let completedAt: String?

    private enum CodingKeys: String, CodingKey {
        case name
        case status
        case conclusion
        case number
        case startedAt = "started_at"
        case completedAt = "completed_at"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? ""
        status = try container.decodeIfPresent(String.self, forKey: .status) ?? ""
        conclusion = try container.decodeIfPresent(String.self, forKey: .conclusion)
        number = try container.decodeIfPresent(Int.self, forKey: .number) ?? 0
        startedAt = try container.decodeIfPresent(String.self, forKey: .startedAt)
        completedAt = try container.decodeIfPresent(String.self, forKey: .completedAt)
    }
}

struct IntermediateGitHubArtifact: Decodable {
    let id: Int
    let name: String
    let sizeInBytes: Int
    let expired: Bool
    let createdAt: String?

    private enum CodingKeys: String, CodingKey {
        case id
        case name
        case sizeInBytes = "size_in_bytes"
        case expired
        case createdAt = "created_at"
    }
}

struct IntermediateGitHubArtifacts: Decodable {
    let totalCount: Int
    let artifacts: [IntermediateGitHubArtifact]

    private enum CodingKeys: String, CodingKey {
        case totalCount = "total_count"
        case artifacts
    }

    func page() -> GitHubPage<GitHubRunArtifact> {
        let formatter = ISO8601DateFormatter()
        let items = artifacts.map { artifact in
            GitHubRunArtifact(
                id: artifact.id,
                name: artifact.name,
                sizeInBytes: artifact.sizeInBytes,
                expired: artifact.expired,
                createdAt: artifact.createdAt.flatMap(formatter.date(from:))
            )
        }
        return GitHubPage(items: items, totalCount: totalCount)
    }
}

struct IntermediateGitHubJobs: Decodable {
    let totalCount: Int
    let jobs: [IntermediateGitHubJob]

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
                name: job.name,
                status: job.status,
                conclusion: job.conclusion,
                createdAt: createdAt,
                startedAt: date(job.startedAt),
                completedAt: date(job.completedAt),
                labels: job.labels,
                runnerName: job.runnerName.flatMap { $0.isEmpty ? nil : $0 },
                name: job.name.flatMap { $0.isEmpty ? nil : $0 },
                steps: (job.steps ?? []).map { step in
                    GitHubWorkflowStep(
                        name: step.name,
                        number: step.number,
                        status: step.status,
                        conclusion: step.conclusion,
                        startedAt: date(step.startedAt),
                        completedAt: date(step.completedAt)
                    )
                }
            )
        }
        return GitHubPage(items: items, totalCount: totalCount)
    }
}
