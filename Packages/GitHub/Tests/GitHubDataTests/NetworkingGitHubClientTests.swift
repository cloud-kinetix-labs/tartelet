import Foundation
import GitHubData
import GitHubDomain
import NetworkingDomain
import XCTest

final class NetworkingGitHubClientTests: XCTestCase {
    private let downloadsJSON = """
    [
      {"os": "osx", "architecture": "x64", "download_url": "https://example.com/osx-x64.tar.gz"},
      {"os": "osx", "architecture": "arm64", "download_url": "https://example.com/osx-arm64.tar.gz"},
      {"os": "linux", "architecture": "x64", "download_url": "https://example.com/linux-x64.tar.gz"},
      {"os": "linux", "architecture": "arm64", "download_url": "https://example.com/linux-arm64.tar.gz"},
      {"os": "win", "architecture": "arm64", "download_url": "https://example.com/win-arm64.zip"}
    ]
    """

    func testSelectsMacOSPackageForOrganizationScope() async throws {
        let networkingService = FakeNetworkingService(body: downloadsJSON)
        let client = makeClient(networkingService: networkingService)

        let url = try await client.getRunnerDownloadURL(
            with: GitHubAppAccessToken("access"),
            runnerScope: .organization,
            platform: .macOSARM64
        )

        XCTAssertEqual(url.absoluteString, "https://example.com/osx-arm64-broken.tar.gz")
        XCTAssertEqual(networkingService.requestedPaths, ["/orgs/example-org/actions/runners/downloads"])
    }

    func testSelectsLinuxPackageForRepositoryScope() async throws {
        let networkingService = FakeNetworkingService(body: downloadsJSON)
        let client = makeClient(networkingService: networkingService)

        let url = try await client.getRunnerDownloadURL(
            with: GitHubAppAccessToken("access"),
            runnerScope: .repo,
            platform: .linuxARM64
        )

        XCTAssertEqual(url.absoluteString, "https://example.com/linux-arm64.tar.gz")
        XCTAssertEqual(
            networkingService.requestedPaths,
            ["/repos/example-owner/example-repository/actions/runners/downloads"]
        )
    }

    func testMissingPackageNamesThePlatform() async throws {
        let networkingService = FakeNetworkingService(body: """
        [{"os": "osx", "architecture": "arm64", "download_url": "https://example.com/osx-arm64.tar.gz"}]
        """)
        let client = makeClient(networkingService: networkingService)

        do {
            _ = try await client.getRunnerDownloadURL(
                with: GitHubAppAccessToken("access"),
                runnerScope: .organization,
                platform: .linuxARM64
            )
            XCTFail("Expected the lookup to fail")
        } catch {
            XCTAssertEqual(error.localizedDescription, "Could not find a download for linux (arm64)")
        }
    }

    func testFailedRequestIsReported() async throws {
        let networkingService = FakeNetworkingService(error: URLError(.notConnectedToInternet))
        let client = makeClient(networkingService: networkingService)

        do {
            _ = try await client.getRunnerDownloadURL(
                with: GitHubAppAccessToken("access"),
                runnerScope: .organization,
                platform: .macOSARM64
            )
            XCTFail("Expected the lookup to fail")
        } catch {
            XCTAssertEqual((error as? URLError)?.code, .notConnectedToInternet)
        }
    }
}

private extension NetworkingGitHubClientTests {
    func makeClient(networkingService: FakeNetworkingService) -> NetworkingGitHubClient {
        NetworkingGitHubClient(credentialsStore: FakeGitHubCredentialsStore(), networkingService: networkingService)
    }
}

private final class FakeNetworkingService: NetworkingService {
    private(set) var requestedPaths: [String] = []
    private let result: Result<Data, Error>

    init(body: String) {
        result = .success(Data(body.utf8))
    }

    init(error: Error) {
        result = .failure(error)
    }

    func data(from request: URLRequest) async -> NetworkResponse<Data> {
        requestedPaths.append(request.url?.path() ?? "")
        switch result {
        case let .success(data):
            return .success(with: data)
        case let .failure(error):
            return .failure(withError: error)
        }
    }

    func load<T: Decodable>(_ valueType: T.Type, from request: URLRequest) async -> NetworkResponse<T> {
        await data(from: request).map { parameters in
            NetworkResponse<T>.success(with: try JSONDecoder().decode(T.self, from: parameters.value))
        }
    }
}

private final class FakeGitHubCredentialsStore: GitHubCredentialsStore {
    let organizationName: String? = "example-org"
    let repositoryName: String? = "example-repository"
    let ownerName: String? = "example-owner"
    let appId: String? = "1"
    let privateKey: Data? = nil

    func setOrganizationName(_ organizationName: String?) {}
    func setRepository(_ repositoryName: String?, withOwner ownerName: String?) {}
    func setAppID(_ appID: String?) {}
    func setPrivateKey(_ privateKeyData: Data?) {}
}
