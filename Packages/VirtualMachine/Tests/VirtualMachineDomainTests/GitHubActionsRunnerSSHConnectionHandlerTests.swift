import GitHubDomain
import VirtualMachineDomain
import XCTest

final class GitHubActionsRunnerSSHConnectionHandlerTests: XCTestCase {
    private let virtualMachine = FakeVirtualMachineName(name: "trial-template-1")

    func testMacGuestKeepsTerminalLaunchAndMacPackage() async throws {
        let fixture = try GuestFixture(system: .macOS)
        try fixture.installRunner(.preinstalled)
        let connected = try await connect(fixture)

        XCTAssertEqual(connected.client.requestedPlatforms, [.macOSARM64])
        XCTAssertEqual(fixture.record("open")?.trimmed, startScriptPath(in: fixture))
        XCTAssertNil(fixture.record("systemd-run"))
        XCTAssertTrue(connected.connection.commands.last?.contains("#!/bin/zsh") == true)
        XCTAssertEqual(fixture.record("script-status")?.trimmed, "0")
        XCTAssertEqual(fixture.record("sudo")?.trimmed, "-n shutdown -h now")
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
            configuration: configuration,
            didLaunchRunner: { launched.append($0) }
        )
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
                ["--user", "--quiet", "--collect", "--service-type=exec", startScriptPath(in: fixture)]
                    .joined(separator: "\n")
            )
            XCTAssertTrue(connected.connection.commands.last?.contains("#!/bin/bash") == true)
            XCTAssertEqual(fixture.record("script-status")?.trimmed, "0")
            XCTAssertEqual(fixture.record("sudo")?.trimmed, "-n shutdown -h now")
        }
    }

    func testConfiguresEphemeralRunnerWithAllSettingsInBothScopes() async throws {
        for (scope, url) in [
            (GitHubRunnerScope.organization, "https://github.com/example-org"),
            (.repo, "https://github.com/example-owner/example-repository")
        ] {
            let fixture = try GuestFixture(system: .linux)
            try fixture.installRunner(.preinstalled)
            var configuration = FakeRunnerConfiguration()
            configuration.runnerScope = scope
            _ = try await connect(fixture, configuration: configuration)

            XCTAssertEqual(fixture.record("config-args")?.lines, [
                "--url", url,
                "--unattended",
                "--ephemeral",
                "--replace",
                "--labels", "tartelet-trial,label with space",
                "--name", "Trial Runner 1",
                "--runnergroup", "Trial Group",
                "--work", "_work",
                "--token", FakeGitHubClient.registrationToken,
                "--disableupdate",
                "--no-default-labels"
            ])
            XCTAssertEqual(
                fixture.record("run-directory")?.trimmed,
                fixture.homeURL.appending(component: "actions-runner").path(percentEncoded: false)
            )
        }
    }

    func testOptionalFlagsAreOmittedWhenDisabled() async throws {
        let fixture = try GuestFixture(system: .macOS)
        try fixture.installRunner(.preinstalled)
        var configuration = FakeRunnerConfiguration()
        configuration.runnerDisableUpdates = false
        configuration.runnerDisableDefaultLabels = false
        configuration.runnerName = ""
        _ = try await connect(fixture, configuration: configuration)

        let arguments = try XCTUnwrap(fixture.record("config-args")?.lines)
        XCTAssertFalse(arguments.contains("--disableupdate"))
        XCTAssertFalse(arguments.contains("--no-default-labels"))
        XCTAssertEqual(arguments.last, FakeGitHubClient.registrationToken)
        XCTAssertTrue(arguments.contains("trial-template-1"))
    }

    func testBothHooksAreAppendedOnSeparateLinesAfterExistingEnvironment() async throws {
        for system in [GuestFixture.System.macOS, .linux] {
            let fixture = try GuestFixture(system: system)
            try fixture.installRunner(.preinstalled)
            try fixture.writeHook(named: "pre-run.sh")
            try fixture.writeHook(named: "post-run.sh")
            try "EXISTING=value".write(
                to: fixture.homeURL.appending(path: "actions-runner/.env"),
                atomically: true,
                encoding: .utf8
            )
            _ = try await connect(fixture)

            let hooks = fixture.homeURL.appending(component: ".tartelet").path(percentEncoded: false)
            XCTAssertEqual(fixture.record("run-env")?.lines, [
                "EXISTING=value",
                "ACTIONS_RUNNER_HOOK_JOB_STARTED=\(hooks)/pre-run.sh",
                "ACTIONS_RUNNER_HOOK_JOB_COMPLETED=\(hooks)/post-run.sh"
            ], "\(system)")
        }
    }

    func testDownloadsAndExtractsRunnerIntoCleanHome() async throws {
        let fixture = try GuestFixture(system: .linux)
        try fixture.installRunner(.download)
        _ = try await connect(fixture)

        XCTAssertEqual(fixture.record("curl")?.trimmed, "download")
        XCTAssertNotNil(fixture.record("config-args"))
        XCTAssertNotNil(fixture.record("run-directory"))
    }

    func testExtractsExistingArchiveWithoutDownloading() async throws {
        let fixture = try GuestFixture(system: .macOS)
        try fixture.installRunner(.archiveOnly)
        _ = try await connect(fixture)

        XCTAssertNil(fixture.record("curl"))
        XCTAssertNotNil(fixture.record("config-args"))
    }

    func testPartialInstallStopsBeforeRegistrationAndShutsDown() async throws {
        let fixture = try GuestFixture(system: .linux)
        try fixture.installRunner(.partial)
        _ = try await connect(fixture)

        XCTAssertNil(fixture.record("config-args"))
        XCTAssertNil(fixture.record("curl"))
        XCTAssertNotEqual(fixture.record("script-status")?.trimmed, "0")
        XCTAssertTrue(fixture.record("script-output")?.contains("incomplete") == true)
        XCTAssertEqual(fixture.record("sudo")?.trimmed, "-n shutdown -h now")
    }

    func testFailedDownloadStopsBeforeRegistrationAndShutsDown() async throws {
        let fixture = try GuestFixture(system: .linux)
        _ = try await connect(fixture)

        XCTAssertEqual(fixture.record("curl")?.trimmed, "download")
        XCTAssertNil(fixture.record("config-args"))
        XCTAssertEqual(fixture.record("sudo")?.trimmed, "-n shutdown -h now")
    }

    func testFailedRegistrationAndFailedRunBothShutDown() async throws {
        for (key, expectRun) in [("FIXTURE_CONFIG_STATUS", false), ("FIXTURE_RUN_STATUS", true)] {
            let fixture = try GuestFixture(system: .linux)
            try fixture.installRunner(.preinstalled)
            fixture.environment[key] = "3"
            _ = try await connect(fixture)

            XCTAssertEqual(fixture.record("run-directory") != nil, expectRun, key)
            XCTAssertEqual(fixture.record("script-status")?.trimmed, "3", key)
            XCTAssertEqual(fixture.record("sudo")?.trimmed, "-n shutdown -h now", key)
        }
    }

    func testUnreachableGitHubIsRetriedABoundedNumberOfTimes() async throws {
        let fixture = try GuestFixture(system: .linux)
        try fixture.installRunner(.preinstalled)
        fixture.environment["FIXTURE_CURL_HEAD_STATUS"] = "6"
        _ = try await connect(fixture)

        let sleeps = try XCTUnwrap(fixture.record("sleep")?.lines)
        XCTAssertGreaterThan(sleeps.count, 1)
        XCTAssertLessThanOrEqual(sleeps.count, 60)
        XCTAssertNil(fixture.record("config-args"))
        XCTAssertTrue(fixture.record("script-output")?.contains("GitHub") == true)
        XCTAssertEqual(fixture.record("sudo")?.trimmed, "-n shutdown -h now")
    }

    func testStartScriptIsPrivateAndRemovedOnceRunning() async throws {
        let fixture = try GuestFixture(system: .linux)
        try fixture.installRunner(.preinstalled)
        _ = try await connect(fixture)

        XCTAssertEqual(fixture.record("script-mode")?.trimmed, "-rwx------")
        XCTAssertFalse(FileManager.default.fileExists(atPath: startScriptPath(in: fixture)))
    }

    func testDiagnosticsNeverContainTheTokenOrScript() async throws {
        let fixture = try GuestFixture(system: .linux)
        try fixture.installRunner(.preinstalled)
        let connected = try await connect(fixture)

        let diagnostics = connected.logger.messages.joined(separator: "\n") + connected.connection.stderr
        XCTAssertFalse(diagnostics.contains(FakeGitHubClient.registrationToken))
        XCTAssertFalse(diagnostics.contains("config.sh"))
        XCTAssertFalse(fixture.record("script-output")?.contains(FakeGitHubClient.registrationToken) ?? true)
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
            try await makeHandler(client: FakeGitHubClient(), configuration: FakeRunnerConfiguration(pool: .linux)).didConnect(to: virtualMachine, through: connection)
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

private extension GitHubActionsRunnerSSHConnectionHandlerTests {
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
        try await handler.didConnect(to: virtualMachine, through: connection)
        return Connected(client: client, connection: connection, logger: logger)
    }

    func startScriptPath(in fixture: GuestFixture) -> String {
        fixture.homeURL.appending(path: ".tartelet/start-runner.sh").path(percentEncoded: false)
    }
}

private struct UnsupportedGuest {
    let system: GuestFixture.System
    let unameSystem: String
    let unameMachine: String
}

private struct Connected {
    let client: FakeGitHubClient
    let connection: GuestFixtureSSHConnection
    let logger: FakeLogger
}

extension String {
    var trimmed: String {
        trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var lines: [String] {
        split(separator: "\n", omittingEmptySubsequences: false).map(String.init).filter { !$0.isEmpty }
    }
}
