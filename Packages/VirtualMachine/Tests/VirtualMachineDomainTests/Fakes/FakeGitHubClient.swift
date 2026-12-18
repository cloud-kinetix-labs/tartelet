import Foundation
import GitHubDomain

final class FakeGitHubClient: GitHubClient {
    static let registrationToken = "FAKE-REGISTRATION-TOKEN-7f3a"

    private(set) var requestedPlatforms: [GitHubRunnerPlatform] = []
    private(set) var requestedRegistrationTokenCount = 0
    var downloadError: Error?

    func getAppAccessToken(runnerScope: GitHubRunnerScope) async throws -> GitHubAppAccessToken {
        GitHubAppAccessToken("FAKE-ACCESS-TOKEN")
    }

    func getRunnerRegistrationToken(
        with appAccessToken: GitHubAppAccessToken,
        runnerScope: GitHubRunnerScope
    ) async throws -> GitHubRunnerRegistrationToken {
        requestedRegistrationTokenCount += 1
        return GitHubRunnerRegistrationToken(Self.registrationToken)
    }

    func getRunnerDownloadURL(
        with appAccessToken: GitHubAppAccessToken,
        runnerScope: GitHubRunnerScope,
        platform: GitHubRunnerPlatform
    ) async throws -> URL {
        requestedPlatforms.append(platform)
        if let downloadError {
            throw downloadError
        }
        return URL(string: "https://example.com/actions-runner-\(platform.os)-\(platform.architecture).tar.gz")!
    }
}

final class FakeGitHubCredentialsStore: GitHubCredentialsStore {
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
