import Foundation
import GitHubData
import GitHubDomain
import NetworkingDomain
import Security
import XCTest

final class NetworkingGitHubJobHistoryClientTests: XCTestCase {
    func testHistoryTokenIsLimitedToReadingActionsAndMetadata() async throws {
        let service = RoutedNetworkingService([
            "/app/installations": .ok(#"[{"id": 7, "app_id": 1, "account": {"login": "example-org"}}]"#),
            "/app/installations/7/access_tokens": .ok(#"{"token": "history-token"}"#)
        ])
        let client = try makeClient(service, privateKey: makePrivateKey())

        let token = try await client.getHistoryAccessToken(runnerScope: .organization)

        XCTAssertEqual(token.rawValue, "history-token")
        let body = try XCTUnwrap(service.bodies["/app/installations/7/access_tokens"])
        let permissions = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: [String: String]])
        XCTAssertEqual(permissions, ["permissions": ["actions": "read", "metadata": "read"]])
    }

    func testRefusedHistoryPermissionIsReportedWithoutFallingBackToAWiderToken() async throws {
        let service = RoutedNetworkingService([
            "/app/installations": .ok(#"[{"id": 7, "app_id": 1, "account": {"login": "example-org"}}]"#),
            "/app/installations/7/access_tokens": .status(422)
        ])
        let client = try makeClient(service, privateKey: makePrivateKey())

        do {
            _ = try await client.getHistoryAccessToken(runnerScope: .organization)
            XCTFail("Expected the token request to be refused")
        } catch {
            XCTAssertEqual(error as? GitHubJobHistoryError, .permissionNotGranted, "\(error)")
        }
        XCTAssertEqual(service.requestedPaths.filter { $0.hasSuffix("access_tokens") }.count, 1)
    }

    func testRepositoryScopeReadsOnlyTheConfiguredRepository() async throws {
        let service = RoutedNetworkingService([:])
        let client = try makeClient(service)

        let page = try await client.getRepositories(with: GitHubAppAccessToken("t"), runnerScope: .repo, page: 1)

        XCTAssertEqual(page.items, ["example-owner/example-repository"])
        XCTAssertEqual(page.totalCount, 1)
        XCTAssertEqual(service.requestedPaths, [])
    }

    func testOrganizationScopeListsTheInstallationsRepositories() async throws {
        let service = RoutedNetworkingService([
            "/installation/repositories": .ok(#"{"total_count": 3, "repositories": [{"full_name": "example-org/a"}, {"full_name": "example-org/b"}]}"#)
        ])
        let client = try makeClient(service)

        let page = try await client.getRepositories(with: GitHubAppAccessToken("t"), runnerScope: .organization, page: 1)

        XCTAssertEqual(page.items, ["example-org/a", "example-org/b"])
        XCTAssertEqual(page.totalCount, 3)
        XCTAssertEqual(service.queries["/installation/repositories"], "per_page=100&page=1")
    }

    func testRunsAreFilteredByCreationDate() async throws {
        let service = RoutedNetworkingService([
            "/repos/example-org/a/actions/runs": .ok(#"{"total_count": 2, "workflow_runs": [{"id": 11}, {"id": 12}]}"#)
        ])
        let client = try makeClient(service)

        let page = try await client.getWorkflowRunIDs(
            with: GitHubAppAccessToken("t"),
            repository: "example-org/a",
            createdSince: Date(timeIntervalSince1970: 1_900_000_000),
            page: 2
        )

        XCTAssertEqual(page.items, [11, 12])
        XCTAssertEqual(
            service.queries["/repos/example-org/a/actions/runs"]?.removingPercentEncoding,
            "created=>=2030-03-17T17:46:40Z&per_page=100&page=2"
        )
    }

    func testJobsOfEveryAttemptAreDecodedWithNameAndStepsWithoutLogsOrOutput() async throws {
        let service = RoutedNetworkingService([
            "/repos/example-org/a/actions/runs/11/jobs": .ok("""
            {"total_count": 2, "jobs": [
              {"id": 101, "run_id": 11, "run_attempt": 1, "workflow_name": "CI", "name": "build",
               "status": "completed", "conclusion": "cancelled",
               "created_at": "2030-01-01T10:00:00Z", "started_at": "2030-01-01T10:01:00Z",
               "completed_at": "2030-01-01T10:02:00Z", "labels": ["self-hosted", "Linux"],
               "runner_name": "linux 1", "runner_group_name": "Default",
               "logs_url": "https://example.invalid/logs",
               "steps": [{"name": "Checkout", "status": "completed", "conclusion": "success", "number": 1,
                          "started_at": "2030-01-01T10:01:00Z", "completed_at": "2030-01-01T10:01:10Z"}]},
              {"id": 102, "run_id": 11, "run_attempt": 2, "workflow_name": "CI", "name": "build",
               "status": "queued", "conclusion": null,
               "created_at": "2030-01-01T10:05:00Z", "started_at": "2030-01-01T10:05:00Z",
               "completed_at": null, "labels": ["self-hosted", "Linux"],
               "runner_name": null, "runner_group_name": null}
            ]}
            """)
        ])
        let client = try makeClient(service)

        let page = try await client.getJobs(with: GitHubAppAccessToken("t"), repository: "example-org/a", runID: 11, page: 1)

        XCTAssertEqual(service.queries["/repos/example-org/a/actions/runs/11/jobs"], "filter=all&per_page=100&page=1")
        XCTAssertEqual(page.totalCount, 2)
        XCTAssertEqual(page.items, [decodedBuildJob(), decodedQueuedJob()])
    }

    func testRunArtifactsAreListedWithoutDownloadingLogs() async throws {
        let service = RoutedNetworkingService([
            "/repos/example-org/a/actions/runs/11/artifacts": .ok("""
            {"total_count": 1, "artifacts": [
              {"id": 90, "name": "unit-results", "size_in_bytes": 120, "expired": false,
               "created_at": "2030-01-01T10:02:00Z"}
            ]}
            """)
        ])
        let client = try makeClient(service)

        let page = try await client.getRunArtifacts(with: GitHubAppAccessToken("t"), repository: "example-org/a", runID: 11, page: 1)

        XCTAssertEqual(page.items, [
            GitHubRunArtifact(
                id: 90, name: "unit-results", sizeInBytes: 120, expired: false,
                createdAt: Date(timeIntervalSince1970: 1_893_492_120)
            )
        ])
        XCTAssertFalse(service.requestedPaths.contains { $0.contains("logs") })
    }

    func testRateLimitingIsNotMistakenForAMissingPermission() async throws {
        let service = RoutedNetworkingService([
            "/repos/example-org/primary/actions/runs": .status(403, headers: ["x-ratelimit-remaining": "0"]),
            "/repos/example-org/secondary/actions/runs": .status(403, headers: ["retry-after": "60"]),
            "/repos/example-org/too-many/actions/runs": .status(429)
        ])
        let client = try makeClient(service)

        for repository in ["example-org/primary", "example-org/secondary", "example-org/too-many"] {
            do {
                _ = try await client.getWorkflowRunIDs(with: GitHubAppAccessToken("t"), repository: repository, createdSince: Date(), page: 1)
                XCTFail("Expected \(repository) to fail")
            } catch {
                XCTAssertEqual(error as? GitHubJobHistoryError, .rateLimited, "\(repository): \(error)")
            }
        }
    }

    func testMissingRepositoryAndMissingPermissionAreDistinguished() async throws {
        let service = RoutedNetworkingService([
            "/repos/example-org/gone/actions/runs": .status(404),
            "/repos/example-org/private/actions/runs": .status(403)
        ])
        let client = try makeClient(service)

        for (repository, expected) in [
            ("example-org/gone", GitHubJobHistoryError.repositoryNotFound("example-org/gone")),
            ("example-org/private", GitHubJobHistoryError.permissionNotGranted)
        ] {
            do {
                _ = try await client.getWorkflowRunIDs(
                    with: GitHubAppAccessToken("t"),
                    repository: repository,
                    createdSince: Date(),
                    page: 1
                )
                XCTFail("Expected \(repository) to fail")
            } catch {
                XCTAssertEqual(error as? GitHubJobHistoryError, expected)
            }
        }
    }
}

private extension NetworkingGitHubJobHistoryClientTests {
    func decodedBuildJob() -> GitHubWorkflowJob {
        GitHubWorkflowJob(
            id: 101,
            runID: 11,
            runAttempt: 1,
            workflowName: "CI",
            status: "completed",
            conclusion: "cancelled",
            createdAt: Date(timeIntervalSince1970: 1_893_492_000),
            startedAt: Date(timeIntervalSince1970: 1_893_492_060),
            completedAt: Date(timeIntervalSince1970: 1_893_492_120),
            labels: ["self-hosted", "Linux"],
            runnerName: "linux 1",
            name: "build",
            steps: [
                GitHubWorkflowStep(
                    name: "Checkout", number: 1, status: "completed", conclusion: "success",
                    startedAt: Date(timeIntervalSince1970: 1_893_492_060),
                    completedAt: Date(timeIntervalSince1970: 1_893_492_070)
                )
            ]
        )
    }

    func decodedQueuedJob() -> GitHubWorkflowJob {
        GitHubWorkflowJob(
            id: 102,
            runID: 11,
            runAttempt: 2,
            workflowName: "CI",
            status: "queued",
            conclusion: nil,
            createdAt: Date(timeIntervalSince1970: 1_893_492_300),
            startedAt: Date(timeIntervalSince1970: 1_893_492_300),
            completedAt: nil,
            labels: ["self-hosted", "Linux"],
            runnerName: nil,
            name: "build"
        )
    }

    func makeClient(_ service: RoutedNetworkingService, privateKey: Data? = nil) throws -> NetworkingGitHubClient {
        NetworkingGitHubClient(
            credentialsStore: HistoryCredentialsStore(privateKey: privateKey),
            networkingService: service
        )
    }

    /// A throwaway RSA key in PEM, so the app's JWT can be signed without any real credential.
    /// The JWT library rejects a rare generated key, so keep only one it has signed with.
    func makePrivateKey() throws -> Data {
        for _ in 1 ... 10 {
            var error: Unmanaged<CFError>?
            let attributes: [String: Any] = [kSecAttrKeyType as String: kSecAttrKeyTypeRSA, kSecAttrKeySizeInBits as String: 2_048]
            guard let key = SecKeyCreateRandomKey(attributes as CFDictionary, &error),
                  let der = SecKeyCopyExternalRepresentation(key, &error) as Data? else {
                throw error!.takeRetainedValue() as Error
            }
            let body = der.base64EncodedString(options: [.lineLength64Characters, .endLineWithLineFeed])
            let pem = Data("-----BEGIN RSA PRIVATE KEY-----\n\(body)\n-----END RSA PRIVATE KEY-----\n".utf8)
            if (try? GitHubJWTTokenFactory.makeJWTToken(privateKey: pem, appID: "1")) != nil {
                return pem
            }
        }
        throw XCTSkip("Could not generate a signing key the JWT library accepts")
    }
}

private final class RoutedNetworkingService: NetworkingService, @unchecked Sendable {
    enum Response {
        case ok(String)
        case status(Int, headers: [String: String] = [:])
    }

    private(set) var requestedPaths: [String] = []
    private(set) var queries: [String: String] = [:]
    private(set) var bodies: [String: Data] = [:]
    private let routes: [String: Response]

    init(_ routes: [String: Response]) {
        self.routes = routes
    }

    func data(from request: URLRequest) async -> NetworkResponse<Data> {
        let url = request.url!
        let path = url.path()
        requestedPaths.append(path)
        queries[path] = url.query(percentEncoded: true)
        bodies[path] = request.httpBody
        switch routes[path] {
        case let .ok(body):
            return .success(with: Data(body.utf8), httpURLResponse: response(url, status: 200))
        case let .status(status, headers):
            return .failure(withError: URLError(.badServerResponse), httpURLResponse: response(url, status: status, headers: headers))
        case nil:
            return .failure(withError: URLError(.badServerResponse), httpURLResponse: response(url, status: 500))
        }
    }

    func load<T: Decodable>(_ valueType: T.Type, from request: URLRequest) async -> NetworkResponse<T> {
        await data(from: request).map { parameters in
            NetworkResponse<T>.success(
                with: try JSONDecoder().decode(T.self, from: parameters.value),
                httpURLResponse: parameters.httpURLResponse
            )
        }
    }

    private func response(_ url: URL, status: Int, headers: [String: String] = [:]) -> HTTPURLResponse {
        HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: headers)!
    }
}

private final class HistoryCredentialsStore: GitHubCredentialsStore {
    let organizationName: String? = "example-org"
    let repositoryName: String? = "example-repository"
    let ownerName: String? = "example-owner"
    let appId: String? = "1"
    let privateKey: Data?

    init(privateKey: Data?) {
        self.privateKey = privateKey
    }

    func setOrganizationName(_ organizationName: String?) {}
    func setRepository(_ repositoryName: String?, withOwner ownerName: String?) {}
    func setAppID(_ appID: String?) {}
    func setPrivateKey(_ privateKeyData: Data?) {}
}
