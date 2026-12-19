import Foundation
import GitHubDomain
import NetworkingDomain

extension NetworkingGitHubClient: GitHubJobHistoryClient {
    public func getHistoryAccessToken(runnerScope: GitHubRunnerScope) async throws -> GitHubAppAccessToken {
        // Ask for less than the installation holds. GitHub refuses a permission the app was never
        // granted, so a missing Actions read permission surfaces here instead of being widened.
        let body = try JSONSerialization.data(withJSONObject: ["permissions": ["actions": "read", "metadata": "read"]])
        let request = try await accessTokenRequest(runnerScope: runnerScope, body: body)
        return try await loadHistory(IntermediateGitHubAppAccessToken.self, from: request, repository: nil).map { success in
            GitHubAppAccessToken(success.value.token)
        }
    }

    public func getRepositories(
        with token: GitHubAppAccessToken,
        runnerScope: GitHubRunnerScope,
        page: Int
    ) async throws -> GitHubPage<String> {
        switch runnerScope {
        case .repo:
            guard let ownerName = credentialsStore.ownerName else {
                throw NetworkingGitHubClientError.repositoryOwnerNameUnavailable
            }
            guard let repositoryName = credentialsStore.repositoryName else {
                throw NetworkingGitHubClientError.repositoryNameUnavailable
            }
            return GitHubPage(items: page == 1 ? ["\(ownerName)/\(repositoryName)"] : [], totalCount: 1)
        case .organization:
            let request = historyRequest(path: "/installation/repositories", query: pageQuery(page), token: token)
            let response = try await loadHistory(IntermediateGitHubRepositories.self, from: request, repository: nil)
            return try response.map { success in
                GitHubPage(items: success.value.repositories.map(\.fullName), totalCount: success.value.totalCount)
            }
        }
    }

    public func getWorkflowRunIDs(
        with token: GitHubAppAccessToken,
        repository: String,
        createdSince: Date,
        page: Int
    ) async throws -> GitHubPage<Int> {
        let created = ISO8601DateFormatter().string(from: createdSince)
        let request = historyRequest(
            path: "/repos/\(repository)/actions/runs",
            query: [URLQueryItem(name: "created", value: ">=\(created)")] + pageQuery(page),
            token: token
        )
        let response = try await loadHistory(IntermediateGitHubWorkflowRuns.self, from: request, repository: repository)
        return try response.map { success in
            GitHubPage(items: success.value.workflowRuns.map(\.id), totalCount: success.value.totalCount)
        }
    }

    public func getJobs(
        with token: GitHubAppAccessToken,
        repository: String,
        runID: Int,
        page: Int
    ) async throws -> GitHubPage<GitHubWorkflowJob> {
        let request = historyRequest(
            path: "/repos/\(repository)/actions/runs/\(runID)/jobs",
            query: [URLQueryItem(name: "filter", value: "all")] + pageQuery(page),
            token: token
        )
        return try await loadHistory(IntermediateGitHubJobs.self, from: request, repository: repository).map { success in
            try success.value.page()
        }
    }

    public func getRunArtifacts(
        with token: GitHubAppAccessToken,
        repository: String,
        runID: Int,
        page: Int
    ) async throws -> GitHubPage<GitHubRunArtifact> {
        let request = historyRequest(
            path: "/repos/\(repository)/actions/runs/\(runID)/artifacts",
            query: pageQuery(page),
            token: token
        )
        return try await loadHistory(IntermediateGitHubArtifacts.self, from: request, repository: repository).map { success in
            success.value.page()
        }
    }

    public func downloadArtifact(
        with token: GitHubAppAccessToken,
        repository: String,
        artifactID: Int
    ) async throws -> Data {
        let request = historyRequest(
            path: "/repos/\(repository)/actions/artifacts/\(artifactID)/zip",
            query: [],
            token: token
        )
        let response = await networkingService.data(from: request)
        if case let .failure(parameters) = response {
            let http = parameters.httpURLResponse
            let isRateLimited = http?.value(forHTTPHeaderField: "x-ratelimit-remaining") == "0"
                || http?.value(forHTTPHeaderField: "retry-after") != nil
            switch http?.statusCode {
            case 403 where isRateLimited, 429:
                throw GitHubJobHistoryError.rateLimited
            case 403, 422:
                throw GitHubJobHistoryError.permissionNotGranted
            case 404:
                throw GitHubJobHistoryError.repositoryNotFound(repository)
            default:
                break
            }
        }
        return try response.map(\.value)
    }
}

private extension NetworkingGitHubClient {
    func pageQuery(_ page: Int) -> [URLQueryItem] {
        [URLQueryItem(name: "per_page", value: String(GitHubPage<Int>.pageSize)), URLQueryItem(name: "page", value: String(page))]
    }

    func historyRequest(path: String, query: [URLQueryItem], token: GitHubAppAccessToken) -> URLRequest {
        var request = URLRequest(url: baseURL.appending(path: path).appending(queryItems: query)).addingBearerToken(token.rawValue)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        return request
    }

    /// 403 and 422 mean the token may not read Actions there, unless GitHub says it is rate limiting with a
    /// 403 or 429; 404 means the repository is gone or hidden.
    func loadHistory<T: Decodable>(
        _ type: T.Type,
        from request: URLRequest,
        repository: String?
    ) async throws -> NetworkResponse<T> {
        let response = await networkingService.load(type, from: request)
        if case let .failure(parameters) = response {
            let http = parameters.httpURLResponse
            let isRateLimited = http?.value(forHTTPHeaderField: "x-ratelimit-remaining") == "0"
                || http?.value(forHTTPHeaderField: "retry-after") != nil
            switch http?.statusCode {
            case 403 where isRateLimited, 429:
                throw GitHubJobHistoryError.rateLimited
            case 403, 422:
                throw GitHubJobHistoryError.permissionNotGranted
            case 404:
                if let repository {
                    throw GitHubJobHistoryError.repositoryNotFound(repository)
                }
                throw GitHubJobHistoryError.permissionNotGranted
            default:
                break
            }
        }
        return response
    }
}
