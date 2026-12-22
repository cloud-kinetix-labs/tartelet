import SSHDomain
@testable import VirtualMachineDomain
import XCTest

// The real SSH client throws when a command exits non-zero, so a failed launch arrives as an
// error from the connection rather than as output without the acknowledgement.
final class LaunchCommandFailureTests: XCTestCase {
    func testUnavailableHomeReportsDirectoryCreationFailureBeforeLaunch() async throws {
        let fixture = try GuestFixture(system: .macOS)
        fixture.environment["HOME"] = fixture.rootURL.appending(component: "missing").path
        let connection = GuestFixtureSSHConnection(fixture: fixture)
        do {
            try await makeHandler(client: FakeGitHubClient()).didConnect(to: FakeVirtualMachineName.trialTemplate, through: connection)
            XCTFail("Expected directory creation to fail")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("did not confirm"))
        }
        XCTAssertNil(fixture.record("open"))
        XCTAssertTrue(connection.stderr.contains("create the private runner directory"))
        XCTAssertFalse(connection.stderr.contains(FakeGitHubClient.registrationToken))
    }

    func testFailedLaunchNamesTheStepAndRemovesThePrivateDirectory() async throws {
        for system in [GuestFixture.System.macOS, .linux] {
            let fixture = try GuestFixture(system: system)
            fixture.environment["FIXTURE_LAUNCH_STATUS"] = "1"
            let connection = GuestFixtureSSHConnection(fixture: fixture)
            let configuration = FakeRunnerConfiguration(pool: system == .linux ? .linux : .macOS)
            let handler = makeHandler(client: FakeGitHubClient(), configuration: configuration)
            do {
                try await handler.didConnect(to: FakeVirtualMachineName.trialTemplate, through: connection)
                XCTFail("The launcher failed")
            } catch {
                XCTAssertTrue(error.localizedDescription.contains("did not confirm"))
            }
            let directory = URL(filePath: try startScriptPath(in: fixture)).deletingLastPathComponent()
            XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path))
            XCTAssertTrue(connection.stderr.contains("launch the runner"))
            XCTAssertFalse(connection.stderr.contains(FakeGitHubClient.registrationToken))
        }
    }

    func testLaunchCommandThatExitsNonZeroIsReportedAsUnconfirmedLaunch() async throws {
        let logger = FakeLogger()
        let handler = GitHubActionsRunnerSSHConnectionHandler(
            logger: logger,
            client: FakeGitHubClient(),
            credentialsStore: FakeGitHubCredentialsStore(),
            configuration: FakeRunnerConfiguration(pool: .linux)
        )

        do {
            try await handler.didConnect(to: FakeVirtualMachineName(name: "trial-1"), through: ExitingLaunchConnection())
            XCTFail("Expected the launch to be rejected")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("did not confirm"), error.localizedDescription)
        }
        XCTAssertTrue(
            logger.messages.contains { $0.contains("trial-1") && $0.contains(ExitingLaunchConnection.Failure().localizedDescription) },
            "\(logger.messages)"
        )
    }
}

private final class ExitingLaunchConnection: SSHConnection {
    struct Failure: LocalizedError {
        var errorDescription: String? { "Command exited with status 1" }
    }

    func executeCommand(_ command: String) async throws {}

    func executeCommandReturningOutput(_ command: String, maximumOutputSize: Int) async throws -> String {
        guard command == GitHubActionsRunnerGuest.detectionCommand else {
            throw Failure()
        }
        return "Linux\naarch64\n"
    }

    func close() async throws {}
}
