import ControlProtocol
import Foundation
import VirtualMachineDomain
import VirtualMachineTestSupport
import XCTest

/// Running a command in a manual or role VM through the shipped `tartelet` binary: `vm exec`.
@MainActor
final class VMExecHarnessTests: XCTestCase {
    private static let plantedPassword = "planted-guest-password-NEVER-PRINT-exec"
    private static let plantedUsername = "guest-admin-NEVER-PRINT-exec"

    private var rig: SlotRig?
    private var harness: CLIBinaryHarness?

    override func tearDown() async throws {
        rig?.world.stopPools()
        rig?.stopServer()
        rig = nil
        harness = nil
        try await super.tearDown()
    }

    private func started() async throws -> (SlotRig, CLIBinaryHarness) {
        let binary = try CLIBinaryHarness.requireBinary()
        let rig = try await SlotRig()
        rig.world.configurePoolsReady()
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

    private func markRunning(_ rig: SlotRig, _ name: String) {
        rig.world.host.libraries[rig.world.selectedLibrary, default: [:]][name] = .running
        let id = ManualMachineID(library: rig.world.selectedLibrary, name: name)
        if !rig.world.host.running.contains(id) {
            rig.world.host.running.append(id)
        }
    }

    func testVMExecRunsACommandInARunningManualVMAndKeepsTheGuestExitInTheResult() async throws {
        let (rig, harness) = try await started()
        markRunning(rig, "ci-mac")
        rig.world.host.execResult = GuestCommandResult(exitCode: 7, stdout: "out\n", stderr: "err\n")

        let reply = try await run(harness, ["vm", "exec", "ci-mac", "--", "/bin/echo", "a b", "--flag", "-n"])
        XCTAssertEqual(reply.exit, 0, reply.stdoutText)
        XCTAssertEqual(reply.json["ok"] as? Bool, true)
        XCTAssertEqual(reply.result["exitCode"] as? Int, 7)
        XCTAssertEqual(reply.result["stdout"] as? String, "out\n")
        XCTAssertEqual(reply.result["stderr"] as? String, "err\n")
        XCTAssertEqual(reply.result["stdoutTruncated"] as? Bool, false)
        XCTAssertEqual(reply.result["stderrTruncated"] as? Bool, false)
        XCTAssertEqual(
            rig.world.host.execCommands.last?.command.arguments, ["/bin/echo", "a b", "--flag", "-n"],
            "command arguments are passed through unchanged"
        )
        XCTAssertTrue(rig.world.host.launched.isEmpty, "vm exec never starts a VM")
        assertNoSecret(reply, [Self.plantedPassword, Self.plantedUsername], logs: rig.logs.text)
    }

    func testVMExecRunsInASlotsRoleVMIncludingALauncherRole() async throws {
        let (rig, harness) = try await started()
        try await rig.standardSetup()
        markRunning(rig, "ci-mac")

        let role = try await run(harness, ["vm", "exec", "ci-mac", "--", "/usr/bin/true"])
        XCTAssertEqual(role.exit, 0, role.stdoutText)
        XCTAssertEqual(role.result["exitCode"] as? Int, 0)
        XCTAssertEqual(role.result["vm"] as? String, "ci-mac")

        rig.qa.status = "running (pid 7)"
        markRunning(rig, "qa-1")
        let launcher = try await run(harness, ["vm", "exec", "qa-1", "--timeout", "9", "--user", "admin", "--", "id", "-un"])
        XCTAssertEqual(launcher.exit, 0, launcher.stdoutText)
        XCTAssertEqual(launcher.result["vm"] as? String, "qa-1")
        XCTAssertEqual(rig.world.host.execCommands.last?.id, ManualMachineID(library: rig.world.selectedLibrary, name: "qa-1"))
        XCTAssertEqual(rig.world.host.execCommands.last?.command.user, "admin")
        XCTAssertEqual(rig.world.host.execCommands.last?.command.arguments, ["id", "-un"])
        XCTAssertTrue(rig.world.host.launched.isEmpty)
        XCTAssertTrue(rig.world.launcher.ran.allSatisfy { !$0.contains(" up") }, "exec does not start a launcher VM")
    }

    func testVMExecPassesUserAndTimeoutAndRefusesMissingCommandOrBadTimeout() async throws {
        let (rig, harness) = try await started()
        markRunning(rig, "ci-mac")

        let flagged = try await run(
            harness, ["vm", "exec", "ci-mac", "--timeout", "9", "--user", "admin", "--", "sh", "-c", "echo \"$HOME\""]
        )
        XCTAssertEqual(flagged.exit, 0, flagged.stdoutText)
        XCTAssertEqual(rig.world.host.execCommands.last?.command.user, "admin")
        XCTAssertEqual(rig.world.host.execCommands.last?.command.timeout, .seconds(9))
        XCTAssertEqual(rig.world.host.execCommands.last?.command.arguments, ["sh", "-c", "echo \"$HOME\""])

        for arguments in [
            ["vm", "exec", "ci-mac"],
            ["vm", "exec", "ci-mac", "--"],
            ["vm", "exec", "ci-mac", "--timeout", "soon", "--", "true"],
            ["vm", "exec", "ci-mac", "--timeout", "0", "--", "true"],
            ["vm", "exec", "ci-mac", "--timeout", "541", "--", "true"],
            ["vm", "exec", "ci-mac", "--timeout", "--", "true"]
        ] {
            let reply = try await run(harness, arguments)
            XCTAssertEqual(reply.exit, 2, arguments.joined(separator: " ") + " " + reply.stdoutText)
            XCTAssertEqual(reply.code, "usage")
        }
        XCTAssertEqual(rig.world.host.execCommands.count, 1, "a usage error asks no guest")
    }

    func testStoppedVMIsRefusedAndNeverStarted() async throws {
        let (rig, harness) = try await started()
        XCTAssertEqual(rig.world.host.libraries[rig.world.selectedLibrary]?["ci-mac"], .stopped)

        let reply = try await run(harness, ["vm", "exec", "ci-mac", "--", "/usr/bin/true"])
        XCTAssertEqual(reply.exit, 1, reply.stdoutText)
        XCTAssertEqual(reply.code, "notRunning")
        XCTAssertEqual(rig.world.host.libraries[rig.world.selectedLibrary]?["ci-mac"], .stopped)
        XCTAssertTrue(rig.world.host.launched.isEmpty)
        XCTAssertTrue(rig.world.host.execCommands.isEmpty, "nothing runs in a stopped VM")
    }

    func testEphemeralRunnerGuestIsRefusedAndNothingRuns() async throws {
        let (rig, harness) = try await started()
        let clone = "mac-template-1"
        rig.world.host.libraries[rig.world.selectedLibrary, default: [:]][clone] = .running
        rig.world.host.running.append(ManualMachineID(library: rig.world.selectedLibrary, name: clone))

        let reply = try await run(harness, ["vm", "exec", clone, "--", "/usr/bin/true"])
        XCTAssertEqual(reply.exit, 1, reply.stdoutText)
        XCTAssertEqual(reply.code, "poolGuest")
        let message = reply.error?["message"] as? String ?? ""
        XCTAssertTrue(message.contains(clone), message)
        XCTAssertTrue(rig.world.host.execCommands.isEmpty, "nothing runs in a pool guest")
        XCTAssertTrue(rig.world.host.launched.isEmpty)

        let linux = "linux-template-1"
        rig.world.host.libraries[rig.world.selectedLibrary, default: [:]][linux] = .running
        let linuxReply = try await run(harness, ["vm", "exec", linux, "--", "/usr/bin/true"])
        XCTAssertEqual(linuxReply.exit, 1, linuxReply.stdoutText)
        XCTAssertEqual(linuxReply.code, "poolGuest")
        XCTAssertTrue(rig.world.host.execCommands.isEmpty)
    }

    func testTimeoutStopsWaitingWithExitSeventyFive() async throws {
        let (rig, harness) = try await started()
        markRunning(rig, "ci-mac")
        rig.world.host.execDelay = .seconds(3)

        let reply = try await run(harness, ["vm", "exec", "ci-mac", "--timeout", "1", "--", "/bin/sleep", "30"])
        XCTAssertEqual(reply.exit, 75, reply.stdoutText)
        XCTAssertEqual(reply.code, "timedOut")
        XCTAssertTrue(rig.world.host.launched.isEmpty)
    }

    func testOutputOverTheDocumentedCapIsTruncated() async throws {
        let (rig, harness) = try await started()
        markRunning(rig, "ci-mac")
        rig.world.host.execResult = GuestCommandResult(
            exitCode: 0, stdout: "kept-stdout", stderr: "kept-stderr", stdoutTruncated: true, stderrTruncated: true
        )

        let reply = try await run(harness, ["vm", "exec", "ci-mac", "--", "/usr/bin/yes"])
        XCTAssertEqual(reply.exit, 0, reply.stdoutText)
        XCTAssertEqual(reply.result["stdout"] as? String, "kept-stdout")
        XCTAssertEqual(reply.result["stderr"] as? String, "kept-stderr")
        XCTAssertEqual(reply.result["stdoutTruncated"] as? Bool, true)
        XCTAssertEqual(reply.result["stderrTruncated"] as? Bool, true)
        XCTAssertEqual(GuestCommand.outputLimit, 1 << 20, "the documented cap is 1 MiB")
    }

    func testFailureToReachTheGuestExitsOneAndCredentialsNeverAppear() async throws {
        let (rig, harness) = try await started()
        markRunning(rig, "ci-mac")
        rig.world.ssh[.macOS]?.username = Self.plantedUsername
        rig.world.ssh[.macOS]?.password = Self.plantedPassword
        rig.world.host.execFailure = GuestCommandError(.guestAgent, "the guest agent did not answer")

        let reply = try await run(harness, ["vm", "exec", "ci-mac", "--", "/usr/bin/true"])
        XCTAssertEqual(reply.exit, 1, reply.stdoutText)
        XCTAssertEqual(reply.code, "guestAgent")
        assertNoSecret(reply, [Self.plantedPassword, Self.plantedUsername, "secret"], logs: rig.logs.text)

        rig.world.host.execFailure = nil
        rig.world.host.execResult = GuestCommandResult(exitCode: 0, stdout: "ok\n")
        let success = try await run(harness, ["vm", "exec", "ci-mac", "--", "/usr/bin/true"])
        XCTAssertEqual(success.exit, 0, success.stdoutText)
        assertNoSecret(success, [Self.plantedPassword, Self.plantedUsername, "runner", "secret"], logs: rig.logs.text)
    }

    func testNoRunningAppExitsSixtyNine() async throws {
        let binary = try CLIBinaryHarness.requireBinary()
        let missing = CLIBinaryHarness(binary: binary, socketPath: "/tmp/tt-cli-missing-\(UUID().uuidString.prefix(8)).sock")
        let reply = try await missing.run(["vm", "exec", "ci-mac", "--", "/usr/bin/true"])
        CLIEnvelope.assertValid(reply)
        XCTAssertEqual(reply.exit, 69)
        XCTAssertEqual(reply.code, "not-running")
    }

    func testRepliesMatchTheSchemasTheCommandReportsAndMCPExposesTheSameTool() async throws {
        let (rig, harness) = try await started()
        markRunning(rig, "ci-mac")
        rig.world.ssh[.macOS]?.username = Self.plantedUsername
        rig.world.ssh[.macOS]?.password = Self.plantedPassword

        let schemaReply = try await run(harness, ["schema"])
        let commands = try XCTUnwrap(schemaReply.result["commands"] as? [[String: Any]])
        let envelope = try XCTUnwrap(schemaReply.result["envelope"] as? [String: Any])
        let command = try XCTUnwrap(commands.first { ($0["words"] as? [String]) == ["vm", "exec"] })
        let flags = (command["flags"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }
        XCTAssertEqual(Set(flags), ["--timeout", "--user", "--host"])
        XCTAssertEqual(command["rest"] as? String, "COMMAND")
        XCTAssertEqual(command["writes"] as? Bool, true)
        XCTAssertEqual(command["destructive"] as? Bool, true)
        let errors = (command["errors"] as? [[String: Any]] ?? [])
        XCTAssertTrue(errors.contains { $0["code"] as? String == "poolGuest" && $0["exit"] as? Int == 1 })
        XCTAssertTrue(errors.contains { $0["code"] as? String == "timedOut" && $0["exit"] as? Int == 75 })
        XCTAssertTrue(errors.contains { $0["code"] as? String == "notRunning" && $0["exit"] as? Int == 1 })
        XCTAssertNotNil(command["resultSchema"] as? [String: Any])
        XCTAssertNotNil(command["errorSchema"] as? [String: Any])

        func check(_ arguments: [String]) async throws -> CLIBinaryHarness.Reply {
            let reply = try await run(harness, arguments)
            ControlJSONSchemaCheck.assertValid(reply.json, schema: envelope)
            if reply.ok {
                let schema = try XCTUnwrap(command["resultSchema"] as? [String: Any])
                ControlJSONSchemaCheck.assertValid(try XCTUnwrap(reply.json["result"]), schema: schema)
            } else {
                let schema = try XCTUnwrap(command["errorSchema"] as? [String: Any])
                ControlJSONSchemaCheck.assertValid(try XCTUnwrap(reply.json["error"]), schema: schema)
            }
            return reply
        }

        let success = try await check(["vm", "exec", "ci-mac", "--", "/usr/bin/true"])
        XCTAssertEqual(success.exit, 0, success.stdoutText)
        assertNoSecret(success, [Self.plantedPassword, Self.plantedUsername], logs: rig.logs.text)
        _ = try await check(["vm", "exec", "no-such-vm", "--", "/usr/bin/true"])
        _ = try await check(["vm", "exec", "ci-mac"])
        _ = try await check(["vm", "exec", "mac-template-1", "--", "/usr/bin/true"])

        let mcp = MCPBinaryHarness(binary: harness.binary, socketPath: rig.socket)
        try await Self.offMain { try mcp.start() }
        defer { mcp.stop() }
        let tools = try await Self.offMain { try mcp.listTools() }
        let tool = try XCTUnwrap(tools.first { $0["name"] as? String == "vm_exec" })
        let input = try XCTUnwrap(tool["inputSchema"] as? [String: Any])
        let properties = try XCTUnwrap(input["properties"] as? [String: Any])
        XCTAssertNotNil(properties["name"])
        XCTAssertNotNil(properties["timeout"])
        XCTAssertNotNil(properties["user"])
        XCTAssertNotNil(properties["command"])
        let call = try await Self.offMain {
            try mcp.call("vm_exec", arguments: ["name": "ci-mac", "command": ["/usr/bin/true"]])
        }
        XCTAssertEqual(call.exit, 0, call.text)
        XCTAssertEqual(call.result["exitCode"] as? Int, 0)
        XCTAssertFalse(call.text.contains(Self.plantedPassword))
        XCTAssertFalse(call.envelopeText.contains(Self.plantedPassword))
    }

    private func assertNoSecret(
        _ reply: CLIBinaryHarness.Reply, _ secrets: [String], logs: String,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        for secret in secrets where !secret.isEmpty {
            XCTAssertFalse(reply.stdoutText.contains(secret), "stdout leaked a secret", file: file, line: line)
            XCTAssertFalse(reply.stderr.contains(secret), "stderr leaked a secret", file: file, line: line)
            XCTAssertFalse(logs.contains(secret), "logs leaked a secret", file: file, line: line)
        }
    }

    private static func offMain<T>(_ work: @escaping () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global().async {
                do {
                    continuation.resume(returning: try work())
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }
}
