import GitHubDomain
import VirtualMachineDomain
import XCTest

extension FakeVirtualMachineName {
    static let trialTemplate = FakeVirtualMachineName(name: "trial-template-1")
}

extension XCTestCase {
    func makeHandler(
        client: FakeGitHubClient,
        logger: FakeLogger = FakeLogger(),
        configuration: FakeRunnerConfiguration = FakeRunnerConfiguration()
    ) -> GitHubActionsRunnerSSHConnectionHandler {
        GitHubActionsRunnerSSHConnectionHandler(
            logger: logger,
            client: client,
            credentialsStore: FakeGitHubCredentialsStore(),
            configuration: configuration
        )
    }

    func connect(
        _ fixture: GuestFixture,
        configuration: FakeRunnerConfiguration = FakeRunnerConfiguration()
    ) async throws -> Connected {
        let client = FakeGitHubClient()
        let logger = FakeLogger()
        let connection = GuestFixtureSSHConnection(fixture: fixture)
        var configuration = configuration
        configuration.pool = fixture.system == .linux ? .linux : .macOS
        let handler = makeHandler(client: client, logger: logger, configuration: configuration)
        try await handler.didConnect(to: FakeVirtualMachineName.trialTemplate, through: connection)
        return Connected(client: client, connection: connection, logger: logger)
    }

    func startScriptPath(in fixture: GuestFixture) -> String {
        fixture.homeURL.appending(path: ".tartelet/start-runner.sh").path(percentEncoded: false)
    }
}

struct Connected {
    let client: FakeGitHubClient
    let connection: GuestFixtureSSHConnection
    let logger: FakeLogger
}

extension String {
    var trimmed: String {
        trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var lines: [String] {
        split(separator: "\n", omittingEmptySubsequences: false).map(Self.init).filter { !$0.isEmpty }
    }
}
