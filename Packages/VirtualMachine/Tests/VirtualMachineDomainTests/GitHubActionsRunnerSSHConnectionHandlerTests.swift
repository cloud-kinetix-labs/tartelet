import GitHubDomain
import VirtualMachineDomain
import XCTest

private let virtualMachine = FakeVirtualMachineName.trialTemplate

final class GitHubActionsRunnerSSHConnectionHandlerTests: XCTestCase {
    func testMacGuestKeepsTerminalLaunchAndMacPackage() async throws {
        let fixture = try GuestFixture(system: .macOS)
        try fixture.installRunner(.preinstalled)
        let connected = try await connect(fixture)

        XCTAssertEqual(connected.client.requestedPlatforms, [.macOSARM64])
        XCTAssertEqual(fixture.record("open")?.trimmed, try startScriptPath(in: fixture))
        XCTAssertNil(fixture.record("systemd-run"))
        XCTAssertTrue(connected.connection.commands.last?.contains("#!/bin/zsh") == true)
        XCTAssertEqual(fixture.record("script-status")?.trimmed, "0")
        XCTAssertEqual(fixture.record("sudo")?.trimmed, "-n shutdown -h now")
    }

    func testScriptSurvivesAcknowledgementUntilGuestExecutesIt() async throws {
        for system in [GuestFixture.System.macOS, .linux] {
            let fixture = try GuestFixture(system: system)
            try fixture.installRunner(.preinstalled)
            fixture.environment["FIXTURE_LAUNCH_STATUS"] = "0"
            _ = try await connect(fixture)

            let path = try startScriptPath(in: fixture)
            XCTAssertTrue(FileManager.default.isExecutableFile(atPath: path))
            XCTAssertNil(fixture.record("run-directory"))
            fixture.environment["FIXTURE_SCRIPT"] = path
            _ = try fixture.run("\"$FIXTURE_SCRIPT\"")
            XCTAssertNotNil(fixture.record("run-directory"))
            XCTAssertFalse(FileManager.default.fileExists(atPath: URL(filePath: path).deletingLastPathComponent().path))
        }
    }

    func testOnlyAnAcknowledgedLaunchIsReportedAsReady() async throws {
        let fixture = try GuestFixture(system: .linux)
        try fixture.installRunner(.preinstalled)
        let launched = Recorder<String>()
        var configuration = FakeRunnerConfiguration()
        configuration.pool = .linux
        let handler = GitHubActionsRunnerSSHConnectionHandler(
            logger: FakeLogger(),
            client: FakeGitHubClient(),
            credentialsStore: FakeGitHubCredentialsStore(),
            configuration: configuration
        ) { launched.append($0) }
        try await handler.didConnect(to: virtualMachine, through: GuestFixtureSSHConnection(fixture: fixture))
        XCTAssertEqual(launched.values, ["trial-template-1"])

        let silent = GuestFixtureSSHConnection(fixture: fixture)
        silent.stdoutOverride = "launched?\n"
        try? await handler.didConnect(to: virtualMachine, through: silent)
        XCTAssertEqual(launched.values, ["trial-template-1"], "an unacknowledged launch is not readiness")
    }

    func testLinuxGuestLaunchesDetachedUserServiceWithLinuxPackage() async throws {
        for machine in ["aarch64", "arm64"] {
            let fixture = try GuestFixture(system: .linux, unameMachine: machine)
            try fixture.installRunner(.preinstalled)
            let connected = try await connect(fixture)

            XCTAssertEqual(connected.client.requestedPlatforms, [.linuxARM64])
            XCTAssertNil(fixture.record("open"))
            XCTAssertEqual(
                fixture.record("systemd-run")?.trimmed,
                ["--user", "--quiet", "--collect", "--service-type=exec", try startScriptPath(in: fixture)]
                    .joined(separator: "\n")
            )
            XCTAssertTrue(connected.connection.commands.last?.contains("#!/bin/bash") == true)
            XCTAssertEqual(fixture.record("script-status")?.trimmed, "0")
            XCTAssertEqual(fixture.record("sudo")?.trimmed, "-n shutdown -h now")
        }
    }

    func testUnsupportedGuestsFailBeforeRequestingCredentials() async throws {
        let cases = [
            UnsupportedGuest(system: .linux, unameSystem: "Linux", unameMachine: "x86_64"),
            UnsupportedGuest(system: .macOS, unameSystem: "Darwin", unameMachine: "x86_64"),
            UnsupportedGuest(system: .linux, unameSystem: "FreeBSD", unameMachine: "arm64"),
            UnsupportedGuest(system: .linux, unameSystem: "", unameMachine: "")
        ]
        for guest in cases {
            let fixture = try GuestFixture(
                system: guest.system,
                unameSystem: guest.unameSystem,
                unameMachine: guest.unameMachine
            )
            try fixture.installRunner(.preinstalled)
            let client = FakeGitHubClient()
            let connection = GuestFixtureSSHConnection(fixture: fixture)

            do {
                try await makeHandler(client: client).didConnect(to: virtualMachine, through: connection)
                XCTFail("Expected \(guest.unameSystem) \(guest.unameMachine) to be rejected")
            } catch {
                XCTAssertTrue(error.localizedDescription.contains("not supported"), error.localizedDescription)
            }
            XCTAssertTrue(client.requestedPlatforms.isEmpty)
            XCTAssertEqual(client.requestedRegistrationTokenCount, 0)
            XCTAssertEqual(connection.commands.count, 1)
        }
    }

    func testGuestThatDisagreesWithItsPoolFailsBeforeRequestingCredentials() async throws {
        for (system, pool) in [(GuestFixture.System.linux, RunnerPool.macOS), (.macOS, .linux)] {
            let fixture = try GuestFixture(system: system)
            try fixture.installRunner(.preinstalled)
            let client = FakeGitHubClient()
            let connection = GuestFixtureSSHConnection(fixture: fixture)

            do {
                try await makeHandler(client: client, configuration: FakeRunnerConfiguration(pool: pool))
                    .didConnect(to: virtualMachine, through: connection)
                XCTFail("Expected a \(system) guest in the \(pool) pool to be rejected")
            } catch {
                XCTAssertTrue(error.localizedDescription.contains("pool"), error.localizedDescription)
            }
            XCTAssertTrue(client.requestedPlatforms.isEmpty)
            XCTAssertEqual(client.requestedRegistrationTokenCount, 0)
            XCTAssertEqual(connection.commands.count, 1)
        }
    }

    func testMissingRunnerPackageFailsBeforeRegistrationToken() async throws {
        let fixture = try GuestFixture(system: .linux)
        let client = FakeGitHubClient()
        client.downloadError = URLError(.notConnectedToInternet)
        let connection = GuestFixtureSSHConnection(fixture: fixture)

        do {
            try await makeHandler(client: client, configuration: FakeRunnerConfiguration(pool: .linux)).didConnect(to: virtualMachine, through: connection)
            XCTFail("Expected the download lookup to fail")
        } catch {
            XCTAssertEqual((error as? URLError)?.code, .notConnectedToInternet)
        }
        XCTAssertEqual(client.requestedRegistrationTokenCount, 0)
        XCTAssertEqual(connection.commands.count, 1)
    }

    func testMissingLaunchAcknowledgementIsAnError() async throws {
        let fixture = try GuestFixture(system: .linux)
        try fixture.installRunner(.preinstalled)
        fixture.environment["FIXTURE_LINGER"] = "no"
        let connection = GuestFixtureSSHConnection(fixture: fixture)

        do {
            let handler = makeHandler(client: FakeGitHubClient(), configuration: FakeRunnerConfiguration(pool: .linux))
            try await handler.didConnect(to: virtualMachine, through: connection)
            XCTFail("Expected the launch to be rejected")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("did not confirm"), error.localizedDescription)
        }
        XCTAssertNil(fixture.record("systemd-run"))
        XCTAssertTrue(connection.stderr.contains("lingering"), connection.stderr)
    }

    func testUnexpectedLaunchOutputIsAnError() async throws {
        let fixture = try GuestFixture(system: .macOS)
        try fixture.installRunner(.preinstalled)
        let connection = GuestFixtureSSHConnection(fixture: fixture)
        connection.stdoutOverride = "launched?\n"

        do {
            try await makeHandler(client: FakeGitHubClient()).didConnect(to: virtualMachine, through: connection)
            XCTFail("Expected the launch to be rejected")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("did not confirm"), error.localizedDescription)
        }
    }
}

private struct UnsupportedGuest {
    let system: GuestFixture.System
    let unameSystem: String
    let unameMachine: String
}
