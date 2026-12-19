import Foundation

/// Read-only access to workflow job metadata for local history. Uses a token limited to reading
/// Actions and metadata, so it can never do more than the installation already permits, and it never
/// reads logs or job output. Step names and timings come from the jobs listing; JUnit reports come
/// from artifacts when a job uploaded one.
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
    /// Jobs of every attempt of the run, including each job's name and steps.
    func getJobs(
        with token: GitHubAppAccessToken,
        repository: String,
        runID: Int,
        page: Int
    ) async throws -> GitHubPage<GitHubWorkflowJob>
    /// Artifacts of one workflow run. Empty when the run uploaded none.
    func getRunArtifacts(
        with token: GitHubAppAccessToken,
        repository: String,
        runID: Int,
        page: Int
    ) async throws -> GitHubPage<GitHubRunArtifact>
    /// The zip GitHub stores for one artifact. Never a log archive.
    func downloadArtifact(
        with token: GitHubAppAccessToken,
        repository: String,
        artifactID: Int
    ) async throws -> Data
}

public extension GitHubJobHistoryClient {
    func getRunArtifacts(
        with token: GitHubAppAccessToken,
        repository: String,
        runID: Int,
        page: Int
    ) async throws -> GitHubPage<GitHubRunArtifact> {
        GitHubPage(items: [], totalCount: 0)
    }

    func downloadArtifact(
        with token: GitHubAppAccessToken,
        repository: String,
        artifactID: Int
    ) async throws -> Data {
        Data()
    }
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

public struct GitHubWorkflowStep: Equatable, Sendable {
    public let name: String
    public let number: Int
    public let status: String
    public let conclusion: String?
    public let startedAt: Date?
    public let completedAt: Date?

    public init(
        name: String,
        number: Int,
        status: String,
        conclusion: String?,
        startedAt: Date?,
        completedAt: Date?
    ) {
        self.name = name
        self.number = number
        self.status = status
        self.conclusion = conclusion
        self.startedAt = startedAt
        self.completedAt = completedAt
    }
}

public struct GitHubRunArtifact: Equatable, Sendable {
    public let id: Int
    public let name: String
    public let sizeInBytes: Int
    public let expired: Bool
    public let createdAt: Date?

    public init(id: Int, name: String, sizeInBytes: Int, expired: Bool, createdAt: Date?) {
        self.id = id
        self.name = name
        self.sizeInBytes = sizeInBytes
        self.expired = expired
        self.createdAt = createdAt
    }
}

public struct GitHubWorkflowJob: Equatable, Sendable {
    public let id: Int
    public let runID: Int
    public let runAttempt: Int
    public let workflowName: String?
    public let name: String?
    public let status: String
    public let conclusion: String?
    public let createdAt: Date
    public let startedAt: Date?
    public let completedAt: Date?
    public let labels: [String]
    public let runnerName: String?
    public let steps: [GitHubWorkflowStep]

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
        runnerName: String?,
        name: String? = nil,
        steps: [GitHubWorkflowStep] = []
    ) {
        self.id = id
        self.runID = runID
        self.runAttempt = runAttempt
        self.workflowName = workflowName
        self.name = name
        self.status = status
        self.conclusion = conclusion
        self.createdAt = createdAt
        self.startedAt = startedAt
        self.completedAt = completedAt
        self.labels = labels
        self.runnerName = runnerName
        self.steps = steps
    }
}
