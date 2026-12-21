import GitHubDomain
@testable import VirtualMachineDomain
import XCTest

final class GitHubActionsRunnerStartScriptTests: XCTestCase {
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

    func testLaunchUsesFreshPrivateDirectoriesWithReadOnlyHooks() async throws {
        for system in [GuestFixture.System.macOS, .linux] {
            let fixture = try GuestFixture(system: system)
            try fixture.installRunner(.preinstalled)
            try fixture.writeHook(named: "pre-run.sh")
            let hooks = fixture.homeURL.appending(component: ".tartelet")
            let hook = hooks.appending(component: "pre-run.sh")
            let original = try Data(contentsOf: hook)
            // Match the guest user's access to a root-owned 0755 directory without requiring privileges.
            try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: hooks.path)
            defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hooks.path) }

            var directories = Set<URL>()
            for _ in 0..<2 {
                _ = try await connect(fixture)
                let path = try startScriptPath(in: fixture)
                let directory = URL(filePath: path).deletingLastPathComponent()
                XCTAssertTrue(directories.insert(directory).inserted)
                XCTAssertFalse(path.hasPrefix(hooks.path + "/"))
                XCTAssertEqual(fixture.record("directory-mode")?.trimmed, "drwx------")
                XCTAssertEqual(fixture.record("script-mode")?.trimmed, "-rwx------")
                XCTAssertEqual(fixture.record("script-status")?.trimmed, "0")
                XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path))
            }
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: hooks.path), ["pre-run.sh"])
            XCTAssertEqual(try Data(contentsOf: hook), original)
            let attributes = try FileManager.default.attributesOfItem(atPath: hooks.path)
            XCTAssertEqual(attributes[.posixPermissions] as? Int, 0o555)
        }
    }
}

extension GitHubActionsRunnerStartScriptTests {
    func testAnalyticsHooksStayOffUnlessTheTemplateIsOptedIn() async throws {
        let fixture = try GuestFixture(system: .macOS)
        try fixture.installRunner(.preinstalled)
        try makeCacheShare(in: fixture)
        _ = try await connect(fixture)
        XCTAssertFalse(fixture.record("run-env")?.trimmed.contains("TARTELET_ANALYTICS_HOOKS") ?? false)

        var configuration = FakeRunnerConfiguration()
        configuration.analyticsHooksEnabled = true
        for system in [GuestFixture.System.macOS, .linux] {
            let enabled = try GuestFixture(system: system)
            try enabled.installRunner(.preinstalled)
            try makeCacheShare(in: enabled)
            _ = try await connect(enabled, configuration: configuration)
            let env = try XCTUnwrap(enabled.record("run-env")?.lines, "\(system)")
            XCTAssertTrue(env.contains("TARTELET_ANALYTICS_HOOKS=1"), "\(system)")
            XCTAssertTrue(
                env.contains { $0.hasPrefix("TARTELET_HOOKS_INBOX=") && $0.hasSuffix("/tartelet-hooks") },
                "\(system)"
            )
        }
    }

    func testTheStartScriptLooksForTheLinuxCacheShareAtTheDocumentedMount() {
        let script = GitHubActionsRunnerStartScript(
            guest: .linux,
            downloadURL: URL(string: "https://example.invalid/runner.tgz")!,
            runnerURL: URL(string: "https://github.com/example-org")!,
            runnerName: "Trial Runner 1",
            labels: "tartelet-linux",
            group: "Default",
            registrationToken: "token",
            disableUpdates: false,
            disableDefaultLabels: false,
            analyticsHooksEnabled: true
        ).script
        XCTAssertTrue(script.contains("/mnt/shared/cache"), script)
        XCTAssertTrue(script.contains("TARTELET_HOOKS_INBOX="), script)
    }

    func testEveryDocumentedCacheMountGetsTheHookVariables() async throws {
        let mounts = [
            CacheMount(system: .macOS, root: "Volumes/My Shared Files", share: "Volumes/My Shared Files/cache"),
            CacheMount(system: .linux, root: "mnt/shared", share: "mnt/shared/cache"),
            CacheMount(system: .linux, root: "mnt/cache", share: "mnt/cache"),
            CacheMount(system: .macOS, root: "Volumes/cache", share: "Volumes/cache")
        ]
        for mount in mounts {
            let system = mount.system
            let fixture = try GuestFixture(system: system)
            try fixture.installRunner(.preinstalled)
            let share = fixture.rootURL.appending(path: mount.share)
            try fixture.mountSharedFolders(at: fixture.rootURL.appending(path: mount.root))
            try FileManager.default.createDirectory(at: share, withIntermediateDirectories: true)
            fixture.environment["TARTELET_GUEST_ROOT"] = fixture.rootURL.path(percentEncoded: false)
            var configuration = FakeRunnerConfiguration()
            configuration.analyticsHooksEnabled = true
            _ = try await connect(fixture, configuration: configuration)

            let env = try XCTUnwrap(fixture.record("run-env")?.lines, "\(system) \(mount)")
            XCTAssertTrue(env.contains("TARTELET_ANALYTICS_HOOKS=1"), "\(system) \(mount)")
            XCTAssertTrue(
                env.contains("TARTELET_HOOKS_INBOX=\(share.path(percentEncoded: false))/tartelet-hooks"),
                "\(system) \(mount): \(env)"
            )
            XCTAssertTrue(FileManager.default.fileExists(atPath: share.appending(path: "tartelet-hooks").path))
        }
    }

    func testAPlainCacheFolderIsNotTheHostShare() async throws {
        for system in [GuestFixture.System.macOS, .linux] {
            let fixture = try GuestFixture(system: system)
            try fixture.installRunner(.preinstalled)
            fixture.environment["TARTELET_GUEST_ROOT"] = fixture.rootURL.path(percentEncoded: false)
            let folders = ["Volumes/My Shared Files/cache", "mnt/shared/cache", "mnt/cache", "Volumes/cache"]
                .map { fixture.rootURL.appending(path: $0) } + [fixture.homeURL.appending(path: "cache")]
            for folder in folders {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            }
            var configuration = FakeRunnerConfiguration()
            configuration.analyticsHooksEnabled = true
            _ = try await connect(fixture, configuration: configuration)

            let env = try XCTUnwrap(fixture.record("run-env")?.lines, "\(system)")
            XCTAssertFalse(env.contains("TARTELET_ANALYTICS_HOOKS=1"), "\(system): \(env)")
            XCTAssertFalse(env.contains { $0.hasPrefix("TARTELET_HOOKS_INBOX=") }, "\(system): \(env)")
            XCTAssertEqual(fixture.record("script-status")?.trimmed, "0", "\(system)")
            for folder in folders {
                XCTAssertFalse(
                    FileManager.default.fileExists(atPath: folder.appending(path: "tartelet-hooks").path),
                    "\(system) \(folder.path)"
                )
            }
        }
    }

    func testAPlainCacheFolderDoesNotHideTheRealShare() async throws {
        for (system, plainPath, sharePath) in [
            (GuestFixture.System.linux, "mnt/shared/cache", "mnt/cache"),
            (.macOS, "Volumes/My Shared Files/cache", "Volumes/cache")
        ] {
            let fixture = try GuestFixture(system: system)
            try fixture.installRunner(.preinstalled)
            fixture.environment["TARTELET_GUEST_ROOT"] = fixture.rootURL.path(percentEncoded: false)
            let plain = fixture.rootURL.appending(path: plainPath)
            let share = fixture.rootURL.appending(path: sharePath)
            try FileManager.default.createDirectory(at: plain, withIntermediateDirectories: true)
            try fixture.mountSharedFolders(at: share)
            var configuration = FakeRunnerConfiguration()
            configuration.analyticsHooksEnabled = true
            _ = try await connect(fixture, configuration: configuration)

            let env = try XCTUnwrap(fixture.record("run-env")?.lines, "\(system)")
            XCTAssertTrue(env.contains("TARTELET_ANALYTICS_HOOKS=1"), "\(system): \(env)")
            XCTAssertTrue(
                env.contains("TARTELET_HOOKS_INBOX=\(share.path(percentEncoded: false))/tartelet-hooks"),
                "\(system): \(env)"
            )
            XCTAssertFalse(FileManager.default.fileExists(atPath: plain.appending(path: "tartelet-hooks").path))
        }
    }

    func testABlockedHookInboxDoesNotStopTheRunner() async throws {
        for system in [GuestFixture.System.macOS, .linux] {
            try await assertRunnerStarts(system: system, blockingInboxWith: .file)
            try await assertRunnerStarts(system: system, blockingInboxWith: .brokenLink)
            try await assertRunnerStarts(system: system, blockingInboxWith: .readOnlyShare)
        }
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
}

private extension GitHubActionsRunnerStartScriptTests {
    struct CacheMount {
        let system: GuestFixture.System
        let root: String
        let share: String
    }

    enum BlockedInbox {
        case file
        case brokenLink
        case readOnlyShare
    }

    @discardableResult
    func makeCacheShare(in fixture: GuestFixture) throws -> URL {
        let mount = switch fixture.system {
        case .macOS:
            "Volumes/My Shared Files"
        case .linux:
            "mnt/shared"
        }
        try fixture.mountSharedFolders(at: fixture.rootURL.appending(path: mount))
        let share = fixture.rootURL.appending(path: mount).appending(path: "cache")
        try FileManager.default.createDirectory(at: share, withIntermediateDirectories: true)
        fixture.environment["TARTELET_GUEST_ROOT"] = fixture.rootURL.path(percentEncoded: false)
        return share
    }

    func assertRunnerStarts(system: GuestFixture.System, blockingInboxWith blocked: BlockedInbox) async throws {
        let fixture = try GuestFixture(system: system)
        try fixture.installRunner(.preinstalled)
        let cache = try makeCacheShare(in: fixture)
        let inbox = cache.appending(path: "tartelet-hooks")
        switch blocked {
        case .file:
            try Data("not a folder".utf8).write(to: inbox)
        case .brokenLink:
            try FileManager.default.createSymbolicLink(
                at: inbox, withDestinationURL: cache.appending(path: "missing-hooks")
            )
        case .readOnlyShare:
            try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: cache.path)
        }
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: cache.path)
        }

        var configuration = FakeRunnerConfiguration()
        configuration.analyticsHooksEnabled = true
        _ = try await connect(fixture, configuration: configuration)

        let env = try XCTUnwrap(fixture.record("run-env")?.lines, "\(system) \(blocked)")
        XCTAssertFalse(env.contains("TARTELET_ANALYTICS_HOOKS=1"), "\(system) \(blocked)")
        XCTAssertFalse(env.contains { $0.hasPrefix("TARTELET_HOOKS_INBOX=") }, "\(system) \(blocked)")
        XCTAssertEqual(fixture.record("script-status")?.trimmed, "0", "\(system) \(blocked)")
        switch blocked {
        case .file:
            XCTAssertEqual(try String(contentsOf: inbox, encoding: .utf8), "not a folder")
        case .brokenLink:
            XCTAssertEqual(
                try FileManager.default.destinationOfSymbolicLink(atPath: inbox.path),
                cache.appending(path: "missing-hooks").path
            )
        case .readOnlyShare:
            XCTAssertFalse(FileManager.default.fileExists(atPath: inbox.path))
        }
    }
}
