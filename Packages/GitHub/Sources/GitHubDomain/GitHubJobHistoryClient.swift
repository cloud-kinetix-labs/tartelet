import Foundation

/// Read-only access to workflow job metadata for local history. Uses a token limited to reading
/// Actions and metadata, so it can never do more than the installation already permits, and it never
/// reads logs, steps or job output.
public protocol GitHubJobHistoryClient {
    /// Fails with `GitHubJobHistoryError.permissionNotGranted` when the installation lacks Actions read access.
    func getHistoryAccessToken(runnerScope: GitHubRunnerScope) async throws -> GitHubAppAccessToken
    /// Full names (`owner/name`) of the repositories whose jobs can reach these runners.
    func getRepositories(
        with token: GitHubAppAccessToken,
        runnerScope: GitHubRunnerScope,
        page: Int
    ) async throws -> GitHubPage<String>
    func getWorkflowRunIDs(
        with token: GitHubAppAccessToken,
        repository: String,
        createdSince: Date,
        page: Int
    ) async throws -> GitHubPage<Int>
    /// Jobs of every attempt of the run.
    func getJobs(
        with token: GitHubAppAccessToken,
        repository: String,
        runID: Int,
        page: Int
    ) async throws -> GitHubPage<GitHubWorkflowJob>
}

public struct GitHubPage<Item: Sendable>: Sendable {
    public static var pageSize: Int {
        100
    }

    public let items: [Item]
    public let totalCount: Int

    public init(items: [Item], totalCount: Int) {
        self.items = items
        self.totalCount = totalCount
    }
}

public enum GitHubJobHistoryError: LocalizedError, Equatable {
    case permissionNotGranted
    case repositoryNotFound(String)
    case rateLimited

    public var errorDescription: String? {
        switch self {
        case .permissionNotGranted:
            "The GitHub app is not allowed to read Actions"
        case let .repositoryNotFound(repository):
            "\(repository) was not found"
        case .rateLimited:
            "GitHub's rate limit was reached; try again later"
        }
    }
}

public struct GitHubWorkflowJob: Equatable, Sendable {
    public let id: Int
    public let runID: Int
    public let runAttempt: Int
    public let workflowName: String?
    public let status: String
    public let conclusion: String?
    public let createdAt: Date
    public let startedAt: Date?
    public let completedAt: Date?
    public let labels: [String]
    public let runnerName: String?

    public init(
        id: Int,
        runID: Int,
        runAttempt: Int,
        workflowName: String?,
        status: String,
        conclusion: String?,
        createdAt: Date,
        startedAt: Date?,
        completedAt: Date?,
        labels: [String],
        runnerName: String?
    ) {
        self.id = id
        self.runID = runID
        self.runAttempt = runAttempt
        self.workflowName = workflowName
        self.status = status
        self.conclusion = conclusion
        self.createdAt = createdAt
        self.startedAt = startedAt
        self.completedAt = completedAt
        self.labels = labels
        self.runnerName = runnerName
    }
}
