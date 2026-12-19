import ControlProtocol
import Foundation
import VirtualMachineDomain
import VirtualMachineTestSupport
import XCTest

/// Guest address and readiness through the shipped `tartelet` binary: `vm ip` and `vm wait`.
@MainActor
final class VMGuestHarnessTests: XCTestCase {
    private static let plantedPassword = "planted-guest-password-NEVER-PRINT-7c2e"
    private static let plantedUsername = "guest-admin-NEVER-PRINT"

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

    private func markRunning(_ rig: SlotRig, _ name: String, ip: String? = nil) {
        rig.world.host.libraries[rig.world.selectedLibrary, default: [:]][name] = .running
        let id = ManualMachineID(library: rig.world.selectedLibrary, name: name)
        if !rig.world.host.running.contains(id) {
            rig.world.host.running.append(id)
        }
        if let ip {
            rig.world.host.ipAddresses[name] = ip
        }
    }

    func testVMIPReturnsTheRunningGuestsAddress() async throws {
        let (rig, harness) = try await started()
        markRunning(rig, "ci-mac", ip: "192.168.64.21")

        let reply = try await run(harness, ["vm", "ip", "ci-mac"])
        XCTAssertEqual(reply.exit, 0, reply.stdoutText)
        XCTAssertEqual(reply.result["name"] as? String, "ci-mac")
        XCTAssertEqual(reply.result["address"] as? String, "192.168.64.21")
        XCTAssertTrue(rig.world.host.launched.isEmpty, "vm ip never starts a VM")
    }

    func testVMIPReadsALauncherVMThroughTheTartMachineItRuns() async throws {
        let (rig, harness) = try await started()
        rig.qa.status = "running (pid 7)"
        markRunning(rig, "qa-1", ip: "192.168.64.44")

        let reply = try await run(harness, ["vm", "ip", "qa-1"])
        XCTAssertEqual(reply.exit, 0, reply.stdoutText)
        XCTAssertEqual(reply.result["name"] as? String, "qa-1")
        XCTAssertEqual(reply.result["address"] as? String, "192.168.64.44")
    }

    func testVMIPRefusesAStoppedVMAndNeverStartsIt() async throws {
        let (rig, harness) = try await started()
        XCTAssertEqual(rig.world.host.libraries[rig.world.selectedLibrary]?["ci-mac"], .stopped)

        let reply = try await run(harness, ["vm", "ip", "ci-mac"])
        XCTAssertEqual(reply.exit, 1, reply.stdoutText)
        XCTAssertEqual(reply.code, "notRunning")
        XCTAssertEqual(rig.world.host.libraries[rig.world.selectedLibrary]?["ci-mac"], .stopped)
        XCTAssertTrue(rig.world.host.launched.isEmpty)

        let waited = try await run(harness, ["vm", "ip", "ci-mac", "--wait", "1"])
        XCTAssertEqual(waited.exit, 1, waited.stdoutText)
        XCTAssertEqual(waited.code, "notRunning")
        XCTAssertTrue(rig.world.host.launched.isEmpty)
        XCTAssertEqual(rig.world.host.libraries[rig.world.selectedLibrary]?["ci-mac"], .stopped)
    }

    func testVMIPWaitReturnsWhenTheAddressAppearsAndTimesOutWithExitThree() async throws {
        let (rig, harness) = try await started()
        markRunning(rig, "ci-mac")

        let missing = try await run(harness, ["vm", "ip", "ci-mac"])
        XCTAssertEqual(missing.exit, 1, missing.stdoutText)
        XCTAssertEqual(missing.code, "noAddress")

        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(80))
            rig.world.host.ipAddresses["ci-mac"] = "192.168.64.30"
        }
        let appeared = try await run(harness, ["vm", "ip", "ci-mac", "--wait", "2"])
        XCTAssertEqual(appeared.exit, 0, appeared.stdoutText)
        XCTAssertEqual(appeared.result["address"] as? String, "192.168.64.30")

        rig.world.host.ipAddresses["ci-mac"] = nil
        let timedOut = try await run(harness, ["vm", "ip", "ci-mac", "--wait", "1"])
        XCTAssertEqual(timedOut.exit, 3, timedOut.stdoutText)
        XCTAssertEqual(timedOut.code, "timedOut")
        XCTAssertTrue(rig.world.host.launched.isEmpty)
    }

    func testVMWaitReturnsWhenTheVMIsRunningAndTimesOutWithExitThree() async throws {
        let (rig, harness) = try await started()
        markRunning(rig, "ci-mac")

        let ready = try await run(harness, ["vm", "wait", "ci-mac", "--timeout", "1"])
        XCTAssertEqual(ready.exit, 0, ready.stdoutText)
        XCTAssertEqual(ready.result["name"] as? String, "ci-mac")
        XCTAssertEqual(ready.result["state"] as? String, "running")

        let timedOut = try await run(harness, ["vm", "wait", "linux-1", "--timeout", "1"])
        XCTAssertEqual(timedOut.exit, 3, timedOut.stdoutText)
        XCTAssertEqual(timedOut.code, "timedOut")
        XCTAssertEqual(rig.world.host.libraries[rig.world.selectedLibrary]?["linux-1"], .stopped)
        XCTAssertTrue(rig.world.host.launched.isEmpty, "vm wait never starts a stopped VM")
    }

    func testVMWaitSucceedsForARunningLauncherRoleWithoutStartingIt() async throws {
        let (rig, harness) = try await started()
        rig.qa.status = "running (pid 3)"

        let reply = try await run(harness, ["vm", "wait", "qa-1", "--timeout", "1"])
        XCTAssertEqual(reply.exit, 0, reply.stdoutText)
        XCTAssertEqual(reply.result["name"] as? String, "qa-1")
        XCTAssertEqual(reply.result["state"] as? String, "running")
        XCTAssertTrue(rig.world.launcher.ran.allSatisfy { !$0.contains(" up") }, "wait does not run the launcher start command")
    }

    func testVMWaitSSHWaitsUntilSSHAnswersAndNeverPrintsCredentials() async throws {
        let (rig, harness) = try await started()
        markRunning(rig, "ci-mac", ip: "192.168.64.21")
        rig.world.ssh[.macOS]?.username = Self.plantedUsername
        rig.world.ssh[.macOS]?.password = Self.plantedPassword
        rig.world.sshProbe.answers = false

        let silent = try await run(harness, ["vm", "wait", "ci-mac", "--ssh", "--timeout", "1"])
        XCTAssertEqual(silent.exit, 3, silent.stdoutText)
        XCTAssertEqual(silent.code, "timedOut")
        assertNoSecret(silent, [Self.plantedPassword, Self.plantedUsername], logs: rig.logs.text)

        rig.world.sshProbe.answers = true
        let ready = try await run(harness, ["vm", "wait", "ci-mac", "--ssh", "--timeout", "2"])
        XCTAssertEqual(ready.exit, 0, ready.stdoutText)
        XCTAssertEqual(ready.result["name"] as? String, "ci-mac")
        XCTAssertEqual(ready.result["state"] as? String, "running")
        XCTAssertEqual(ready.result["ssh"] as? Bool, true)
        XCTAssertEqual(rig.world.sshProbe.lastHost, "192.168.64.21")
        XCTAssertEqual(rig.world.sshProbe.lastUsername, Self.plantedUsername)
        assertNoSecret(ready, [Self.plantedPassword, Self.plantedUsername], logs: rig.logs.text)
        XCTAssertTrue(rig.world.host.launched.isEmpty)
    }

    func testVMWaitSSHUsesTheLinuxLoginAndALauncherTartGuest() async throws {
        let (rig, harness) = try await started()
        markRunning(rig, "linux-1", ip: "192.168.64.22")
        rig.world.ssh[.linux]?.username = "linux-guest"
        rig.world.ssh[.linux]?.password = Self.plantedPassword
        rig.world.ssh[.macOS]?.username = Self.plantedUsername
        rig.world.ssh[.macOS]?.password = "macos-password-NEVER-PRINT"
        rig.world.sshProbe.answers = true

        let linux = try await run(harness, ["vm", "wait", "linux-1", "--ssh", "--timeout", "2"])
        XCTAssertEqual(linux.exit, 0, linux.stdoutText)
        XCTAssertEqual(linux.result["ssh"] as? Bool, true)
        XCTAssertEqual(rig.world.sshProbe.lastHost, "192.168.64.22")
        XCTAssertEqual(rig.world.sshProbe.lastUsername, "linux-guest")
        assertNoSecret(linux, [Self.plantedPassword, "linux-guest", "macos-password-NEVER-PRINT"], logs: rig.logs.text)

        rig.qa.status = "running (pid 7)"
        markRunning(rig, "qa-1", ip: "192.168.64.44")
        rig.world.host.specs["qa-1"] = GuestSpec(os: .linux, cpuCount: 2, memoryBytes: 4 << 30)
        let launcher = try await run(harness, ["vm", "wait", "qa-1", "--ssh", "--timeout", "2"])
        XCTAssertEqual(launcher.exit, 0, launcher.stdoutText)
        XCTAssertEqual(rig.world.sshProbe.lastHost, "192.168.64.44")
        XCTAssertEqual(rig.world.sshProbe.lastUsername, "linux-guest")
        XCTAssertTrue(rig.world.host.launched.isEmpty)
        XCTAssertTrue(rig.world.launcher.ran.allSatisfy { !$0.contains(" up") })
    }

    func testVMWaitSSHKeepsWaitingWhenTheLauncherTartGuestIsNotRunningYet() async throws {
        let (rig, harness) = try await started()
        rig.qa.status = "running (pid 3)"

        let timedOut = try await run(harness, ["vm", "wait", "qa-1", "--ssh", "--timeout", "1"])
        XCTAssertEqual(timedOut.exit, 3, timedOut.stdoutText)
        XCTAssertEqual(timedOut.code, "timedOut")
        XCTAssertTrue(rig.world.host.launched.isEmpty)
        XCTAssertTrue(rig.world.launcher.ran.allSatisfy { !$0.contains(" up") })
    }

    func testUnknownAmbiguousAndBadWaitValuesAreRefused() async throws {
        let (rig, harness) = try await started()
        markRunning(rig, "ci-mac", ip: "192.168.64.21")

        let unknownIP = try await run(harness, ["vm", "ip", "no-such-vm"])
        XCTAssertEqual(unknownIP.exit, 2, unknownIP.stdoutText)
        XCTAssertEqual(unknownIP.code, "notFound")

        let unknownWait = try await run(harness, ["vm", "wait", "no-such-vm", "--timeout", "1"])
        XCTAssertEqual(unknownWait.exit, 2, unknownWait.stdoutText)
        XCTAssertEqual(unknownWait.code, "notFound")

        _ = try await run(harness, ["vm", "list"])
        rig.world.host.libraries[rig.world.selectedLibrary, default: [:]]["lab-2"] = .running
        try await rig.world.manualMachines.addReference(library: rig.world.selectedLibrary, name: "lab-2")
        let ambiguous = try await run(harness, ["vm", "ip", "lab-2"])
        XCTAssertEqual(ambiguous.exit, 2, ambiguous.stdoutText)
        XCTAssertEqual(ambiguous.code, "ambiguous")

        for arguments in [
            ["vm", "ip", "ci-mac", "--wait", "soon"],
            ["vm", "ip", "ci-mac", "--wait", "-1"],
            ["vm", "ip", "ci-mac", "--wait"],
            ["vm", "ip", "ci-mac", "--wait", "541"],
            ["vm", "wait", "ci-mac", "--timeout", "soon"],
            ["vm", "wait", "ci-mac", "--timeout", "-1"],
            ["vm", "wait", "ci-mac", "--timeout"],
            ["vm", "wait", "ci-mac", "--timeout", "541"]
        ] {
            let reply = try await run(harness, arguments)
            XCTAssertEqual(reply.exit, 2, arguments.joined(separator: " ") + " " + reply.stdoutText)
            XCTAssertEqual(reply.code, "usage")
        }
    }

    func testVMWaitSSHRefusesWhenTheGuestLoginIsNotSet() async throws {
        let (rig, harness) = try await started()
        markRunning(rig, "ci-mac", ip: "192.168.64.21")
        XCTAssertNil(rig.world.ssh[.macOS]?.username)
        XCTAssertNil(rig.world.ssh[.macOS]?.password)

        let reply = try await run(harness, ["vm", "wait", "ci-mac", "--ssh", "--timeout", "1"])
        XCTAssertEqual(reply.exit, 1, reply.stdoutText)
        XCTAssertEqual(reply.code, "missingSSHCredentials")
        XCTAssertEqual(rig.world.sshProbe.probes, 0, "SSH is not probed without a saved login")
        XCTAssertTrue(rig.world.host.launched.isEmpty)
        XCTAssertFalse(reply.stdoutText.contains("password"))
        XCTAssertFalse(reply.stderr.contains("password"))
    }

    func testNoRunningAppExitsSixtyNineAndProcessExitMatchesTheEnvelope() async throws {
        let binary = try CLIBinaryHarness.requireBinary()
        let missing = CLIBinaryHarness(binary: binary, socketPath: "/tmp/tt-cli-missing-\(UUID().uuidString.prefix(8)).sock")
        for arguments in [["vm", "ip", "ci-mac"], ["vm", "wait", "ci-mac", "--timeout", "1"]] {
            let reply = try await missing.run(arguments)
            CLIEnvelope.assertValid(reply)
            XCTAssertEqual(reply.exit, 69, arguments.joined(separator: " "))
            XCTAssertEqual(reply.code, "not-running")
        }
    }

    func testRepliesMatchTheSchemasTheCommandsReport() async throws {
        let (rig, harness) = try await started()
        markRunning(rig, "ci-mac", ip: "192.168.64.21")
        rig.world.ssh[.macOS]?.username = "admin"
        rig.world.ssh[.macOS]?.password = "secret"
        rig.world.sshProbe.answers = true

        let schemaReply = try await run(harness, ["schema"])
        let commands = try XCTUnwrap(schemaReply.result["commands"] as? [[String: Any]])
        let envelope = try XCTUnwrap(schemaReply.result["envelope"] as? [String: Any])
        let byName = Dictionary(uniqueKeysWithValues: commands.compactMap { command -> (String, [String: Any])? in
            guard let name = (command["words"] as? [String])?.joined(separator: " ") else {
                return nil
            }
            return (name, command)
        })

        func check(_ arguments: [String], command name: String) async throws {
            let reply = try await run(harness, arguments)
            ControlJSONSchemaCheck.assertValid(reply.json, schema: envelope)
            let command = try XCTUnwrap(byName[name], name)
            let flags = (command["flags"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }
            if name == "vm ip" {
                XCTAssertEqual(flags, ["--wait"])
            }
            if name == "vm wait" {
                XCTAssertEqual(Set(flags), ["--ssh", "--timeout"])
            }
            XCTAssertNotNil(command["resultSchema"] as? [String: Any], name)
            XCTAssertNotNil(command["errorSchema"] as? [String: Any], name)
            if reply.ok {
                let schema = try XCTUnwrap(command["resultSchema"] as? [String: Any], name)
                ControlJSONSchemaCheck.assertValid(try XCTUnwrap(reply.json["result"]), schema: schema)
            } else {
                let schema = try XCTUnwrap(command["errorSchema"] as? [String: Any], name)
                ControlJSONSchemaCheck.assertValid(try XCTUnwrap(reply.json["error"]), schema: schema)
            }
        }

        try await check(["vm", "ip", "ci-mac"], command: "vm ip")
        try await check(["vm", "ip", "no-such-vm"], command: "vm ip")
        try await check(["vm", "wait", "ci-mac", "--timeout", "1"], command: "vm wait")
        try await check(["vm", "wait", "ci-mac", "--ssh", "--timeout", "1"], command: "vm wait")
        try await check(["vm", "wait", "no-such-vm", "--timeout", "1"], command: "vm wait")
        try await check(["vm", "ip", "ci-mac", "--wait", "soon"], command: "vm ip")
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
}
