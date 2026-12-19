import ControlData
import ControlProtocol
import Foundation
import SettingsDomain
import VirtualMachineDomain
import XCTest

/// `settings get|set` through the shipped `tartelet` binary and the CLI binary harness.
@MainActor
final class SettingsCLIBinaryHarnessTests: XCTestCase {
    private var rig: SlotRig?
    private var harness: CLIBinaryHarness?

    override func tearDown() async throws {
        rig?.stopServer()
        rig = nil
        harness = nil
        try await super.tearDown()
    }

    private func started() async throws -> (SlotRig, CLIBinaryHarness) {
        let binary = try CLIBinaryHarness.requireBinary()
        let rig = try await SlotRig()
        rig.startServer()
        self.rig = rig
        let harness = CLIBinaryHarness(binary: binary, socketPath: rig.socket)
        self.harness = harness
        return (rig, harness)
    }

    private func run(
        _ harness: CLIBinaryHarness, _ arguments: [String], file: StaticString = #filePath, line: UInt = #line
    ) async throws -> CLIBinaryHarness.Reply {
        let reply = try await harness.run(arguments)
        CLIEnvelope.assertValid(reply, file: file, line: line)
        return reply
    }

    func testSettingsGetReturnsAllNonSecretSettingsAndOneNamedSetting() async throws {
        let (rig, harness) = try await started()
        rig.world.settings.cpuOvercommit = 2
        rig.world.settings[pool: .linux, \.runnerLabels] = "tartelet-linux"
        rig.world.ssh[.linux]?.username = "runner"
        rig.world.ssh[.linux]?.password = "pa55-never-printed"
        rig.world.gitHub.appId = "424242"
        rig.world.gitHub.privateKey = Data("-----BEGIN KEY never printed-----".utf8)
        rig.world.gitHub.organizationName = "example-org"

        let all = try await run(harness, ["settings", "get"])
        XCTAssertEqual(all.exit, 0)
        let settings = try XCTUnwrap(all.result["settings"] as? [String: Any])
        XCTAssertEqual(settings["cpuOvercommit"] as? Int, 2)
        XCTAssertEqual(settings["linux.runnerLabels"] as? String, "tartelet-linux")
        XCTAssertEqual(settings["githubRunnerScope"] as? String, "organization")
        XCTAssertEqual(settings["gitHub.organization"] as? String, "example-org")
        XCTAssertEqual(settings["gitHub.appID"] as? String, "set")
        XCTAssertEqual(settings["gitHub.privateKey"] as? String, "set")
        XCTAssertEqual(settings["linux.sshLogin"] as? String, "set")
        XCTAssertEqual(settings["macOS.sshLogin"] as? String, "unset")
        for secret in ["pa55-never-printed", "424242", "never printed"] {
            XCTAssertFalse(all.stdoutText.contains(secret), "settings get printed a secret")
            XCTAssertFalse(all.stderr.contains(secret), "settings get logged a secret")
        }

        let one = try await run(harness, ["settings", "get", "cpuOvercommit"])
        XCTAssertEqual(one.exit, 0)
        XCTAssertEqual((one.result["settings"] as? [String: Any])?["cpuOvercommit"] as? Int, 2)
        XCTAssertEqual((one.result["settings"] as? [String: Any])?.count, 1)

        let unknown = try await run(harness, ["settings", "get", "no-such-key"])
        XCTAssertEqual(unknown.exit, 2)
        XCTAssertEqual(unknown.code, "notFound")
        XCTAssertTrue((unknown.error?["message"] as? String ?? "").contains("no-such-key"))
    }

    func testSettingsSetSavesAndAFollowingGetReadsTheSameValues() async throws {
        let (rig, harness) = try await started()
        let saved = try await run(harness, [
            "settings", "set", "cpuOvercommit", "3", "linux.count", "4", "startPoolsAtLaunch", "true"
        ])
        XCTAssertEqual(saved.exit, 0)
        XCTAssertEqual(saved.result["changed"] as? Bool, true)
        XCTAssertEqual(saved.result["dryRun"] as? Bool, false)
        let written = try XCTUnwrap(saved.result["settings"] as? [String: Any])
        XCTAssertEqual(written["cpuOvercommit"] as? Int, 3)
        XCTAssertEqual(written["linux.count"] as? Int, 4)
        XCTAssertEqual(written["startPoolsAtLaunch"] as? Bool, true)

        let got = try await run(harness, ["settings", "get"])
        let settings = try XCTUnwrap(got.result["settings"] as? [String: Any])
        XCTAssertEqual(settings["cpuOvercommit"] as? Int, 3)
        XCTAssertEqual(settings["linux.count"] as? Int, 4)
        XCTAssertEqual(settings["startPoolsAtLaunch"] as? Bool, true)
        XCTAssertEqual(rig.world.settings.cpuOvercommit, 3, "the Settings window reads the same store")
        XCTAssertEqual(rig.world.settings[pool: .linux, \.numberOfVirtualMachines], 4)
        XCTAssertTrue(rig.world.settings.startVirtualMachinesOnLaunch)
    }

    func testDryRunReturnsTheDiffAndSavesNothing() async throws {
        let (rig, harness) = try await started()
        XCTAssertEqual(rig.world.settings.cpuOvercommit, 1)
        let dry = try await run(harness, ["settings", "set", "cpuOvercommit", "4", "--dry-run"])
        XCTAssertEqual(dry.exit, 0)
        XCTAssertEqual(dry.result["dryRun"] as? Bool, true)
        XCTAssertEqual(dry.result["changed"] as? Bool, true)
        let diff = try XCTUnwrap(dry.result["diff"] as? [[String: Any]])
        XCTAssertEqual(diff.count, 1)
        XCTAssertEqual(diff[0]["key"] as? String, "cpuOvercommit")
        XCTAssertEqual(diff[0]["old"] as? Int, 1)
        XCTAssertEqual(diff[0]["new"] as? Int, 4)
        XCTAssertEqual(rig.world.settings.cpuOvercommit, 1, "dry-run saved nothing")

        let got = try await run(harness, ["settings", "get", "cpuOvercommit"])
        XCTAssertEqual((got.result["settings"] as? [String: Any])?["cpuOvercommit"] as? Int, 1)
    }

    func testInvalidValuesAreRefusedAndNothingIsSaved() async throws {
        let (rig, harness) = try await started()
        rig.world.settings.cpuOvercommit = 2
        rig.world.settings.githubRunnerScope = .organization

        let wrongType = try await run(harness, ["settings", "set", "cpuOvercommit", "two"])
        XCTAssertEqual(wrongType.exit, 2)
        XCTAssertEqual(wrongType.code, "invalidValue")
        XCTAssertTrue((wrongType.error?["message"] as? String ?? "").contains("cpuOvercommit"))

        let range = try await run(harness, ["settings", "set", "cpuOvercommit", "9"])
        XCTAssertEqual(range.exit, 2)
        XCTAssertEqual(range.code, "invalidValue")
        XCTAssertTrue((range.error?["message"] as? String ?? "").contains("cpuOvercommit"))

        let conflict = try await run(harness, ["settings", "set", "gitHub.repository", "widgets"])
        XCTAssertEqual(conflict.exit, 1)
        XCTAssertEqual(conflict.code, "conflict")
        XCTAssertTrue((conflict.error?["message"] as? String ?? "").contains("gitHub.repository"))

        XCTAssertEqual(rig.world.settings.cpuOvercommit, 2)
        XCTAssertNil(rig.world.gitHub.repositoryName)
    }

    func testAFailedWriteLeavesThePreviousSettingsIntact() async throws {
        let (rig, harness) = try await started()
        rig.world.settings.cpuOvercommit = 2
        rig.world.settings.startVirtualMachinesOnLaunch = false
        rig.world.settingsWriteHook = { index in
            if index == 1 {
                throw SettingsWriteAbort()
            }
        }

        let failed = try await run(harness, ["settings", "set", "cpuOvercommit", "4", "startPoolsAtLaunch", "true"])
        XCTAssertEqual(failed.exit, 70)
        XCTAssertEqual(failed.code, "writeFailed")
        XCTAssertEqual(rig.world.settings.cpuOvercommit, 2)
        XCTAssertFalse(rig.world.settings.startVirtualMachinesOnLaunch)

        let got = try await run(harness, ["settings", "get"])
        let settings = try XCTUnwrap(got.result["settings"] as? [String: Any])
        XCTAssertEqual(settings["cpuOvercommit"] as? Int, 2)
        XCTAssertEqual(settings["startPoolsAtLaunch"] as? Bool, false)
    }

    func testSettingAValueToWhatItAlreadyIsSucceedsAndReportsNoChange() async throws {
        let (rig, harness) = try await started()
        rig.world.settings.cpuOvercommit = 2
        let same = try await run(harness, ["settings", "set", "cpuOvercommit", "2"])
        XCTAssertEqual(same.exit, 0)
        XCTAssertEqual(same.result["changed"] as? Bool, false)
        XCTAssertEqual((same.result["diff"] as? [Any])?.count, 0)
        XCTAssertEqual(rig.world.settings.cpuOvercommit, 2)
    }

    func testSecretWritesAreRefusedAndSecretValuesNeverAppear() async throws {
        let (rig, harness) = try await started()
        rig.world.gitHub.appId = "424242"
        rig.world.gitHub.privateKey = Data("-----BEGIN KEY never printed-----".utf8)
        rig.world.ssh[.macOS]?.username = "admin"
        rig.world.ssh[.macOS]?.password = "pa55-never-printed"

        let refused = try await run(harness, ["settings", "set", "gitHub.appID", "999999"])
        XCTAssertEqual(refused.exit, 1)
        XCTAssertEqual(refused.code, "refused")
        XCTAssertTrue((refused.error?["message"] as? String ?? "").contains("gitHub.appID"))
        for secret in ["424242", "999999", "pa55-never-printed", "never printed"] {
            XCTAssertFalse(refused.stdoutText.contains(secret), "settings set printed a secret")
            XCTAssertFalse(refused.stderr.contains(secret))
        }
        XCTAssertEqual(rig.world.gitHub.appId, "424242")

        let got = try await run(harness, ["settings", "get", "gitHub.privateKey"])
        XCTAssertEqual((got.result["settings"] as? [String: Any])?["gitHub.privateKey"] as? String, "set")
        XCTAssertFalse(got.stdoutText.contains("never printed"))
    }

    func testSettingsCommandsExit69WhenNoAppIsRunning() async throws {
        let binary = try CLIBinaryHarness.requireBinary()
        let missing = "/tmp/tt-cli-missing-\(UUID().uuidString.prefix(8)).sock"
        let harness = CLIBinaryHarness(binary: binary, socketPath: missing)
        for arguments in [["settings", "get"], ["settings", "set", "cpuOvercommit", "2"]] {
            let reply = try await harness.run(arguments)
            CLIEnvelope.assertValid(reply)
            XCTAssertEqual(reply.exit, 69, arguments.joined(separator: " "))
            XCTAssertEqual(reply.code, "not-running")
        }
    }

    func testSchemaDescribesSettingsCommandsAndRealRepliesMatchThoseSchemas() async throws {
        let (rig, harness) = try await started()
        _ = rig
        let schemaReply = try await run(harness, ["schema"])
        let commands = try XCTUnwrap(schemaReply.result["commands"] as? [[String: Any]])
        let envelope = try XCTUnwrap(schemaReply.result["envelope"] as? [String: Any])
        let byName = Dictionary(uniqueKeysWithValues: commands.compactMap { command -> (String, [String: Any])? in
            guard let name = (command["words"] as? [String])?.joined(separator: " ") else {
                return nil
            }
            return (name, command)
        })

        let get = try XCTUnwrap(byName["settings get"])
        let set = try XCTUnwrap(byName["settings set"])
        XCTAssertEqual(get["optionalArguments"] as? [String], ["KEY"])
        XCTAssertEqual(set["repeatingArguments"] as? [String], ["KEY", "VALUE"])
        let setFlags = (set["flags"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }
        XCTAssertEqual(setFlags, ["--dry-run"])
        XCTAssertEqual(set["writes"] as? Bool, true)
        XCTAssertEqual(get["writes"] as? Bool, false)

        func check(_ arguments: [String], command name: String) async throws {
            let reply = try await run(harness, arguments)
            ControlJSONSchemaCheck.assertValid(reply.json, schema: envelope)
            let command = try XCTUnwrap(byName[name])
            if reply.ok {
                let schema = try XCTUnwrap(command["resultSchema"] as? [String: Any])
                ControlJSONSchemaCheck.assertValid(try XCTUnwrap(reply.json["result"]), schema: schema)
            } else {
                let schema = try XCTUnwrap(command["errorSchema"] as? [String: Any])
                ControlJSONSchemaCheck.assertValid(try XCTUnwrap(reply.json["error"]), schema: schema)
            }
        }

        try await check(["settings", "get"], command: "settings get")
        try await check(["settings", "get", "cpuOvercommit"], command: "settings get")
        try await check(["settings", "get", "no-such-key"], command: "settings get")
        try await check(["settings", "set", "cpuOvercommit", "2"], command: "settings set")
        try await check(["settings", "set", "cpuOvercommit", "3", "--dry-run"], command: "settings set")
        try await check(["settings", "set", "cpuOvercommit", "nope"], command: "settings set")
        try await check(["settings", "set"], command: "settings set")
    }

    func testALockedSettingIsRefusedTheWayTheSettingsWindowLocksIt() async throws {
        let (rig, harness) = try await started()
        rig.world.editorStarted = true
        let refused = try await run(harness, ["settings", "set", "macOS.template", "other-template"])
        XCTAssertEqual(refused.exit, 1)
        XCTAssertEqual(refused.code, "refused")
        XCTAssertTrue((refused.error?["message"] as? String ?? "").contains("macOS.template"))

        let allowed = try await run(harness, ["settings", "set", "cpuOvercommit", "2"])
        XCTAssertEqual(allowed.exit, 0)
        XCTAssertEqual(rig.world.settings.cpuOvercommit, 2)

        let scope = try await run(harness, ["settings", "set", "githubRunnerScope", "repo"])
        XCTAssertEqual(scope.exit, 0, "the Settings window leaves the GitHub scope picker enabled")
        XCTAssertEqual(rig.world.settings.githubRunnerScope, .repo)

        let organization = try await run(harness, ["settings", "set", "gitHub.organization", "locked-org"])
        XCTAssertEqual(organization.exit, 1)
        XCTAssertEqual(organization.code, "refused")
        XCTAssertTrue((organization.error?["message"] as? String ?? "").contains("gitHub.organization"))
        XCTAssertNil(rig.world.gitHub.organizationName)
    }
}

private struct SettingsWriteAbort: Error {}
