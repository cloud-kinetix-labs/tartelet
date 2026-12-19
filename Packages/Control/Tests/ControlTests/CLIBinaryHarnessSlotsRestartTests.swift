import ControlData
import ControlProtocol
import Foundation
import VirtualMachineData
import VirtualMachineDomain
import XCTest

/// Unexpected `slots` role restarts, through the shipped `tartelet` binary.
@MainActor
final class CLIBinaryHarnessSlotsRestartTests: XCTestCase {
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

    func testRestartSettingIsOffByDefaultAndManageableFromTheCLI() async throws {
        let (rig, harness) = try await started()
        try await prepareRoles(harness)

        let roles = try await run(harness, ["slots", "roles"])
        XCTAssertEqual(roles.exit, 0, roles.stdoutText)
        let listed = try XCTUnwrap(roles.result["roles"] as? [[String: Any]])
        XCTAssertEqual(listed.map { $0["restart"] as? Bool }, [false, false], "restart is off until an operator turns it on")

        let dry = try await run(harness, ["slots", "role", "restart", "qa-1", "--on", "--dry-run"])
        XCTAssertEqual(dry.exit, 0, dry.stdoutText)
        XCTAssertEqual(dry.result["dryRun"] as? Bool, true)
        let afterDry = try await run(harness, ["slots", "roles"])
        XCTAssertEqual(
            (afterDry.result["roles"] as? [[String: Any]])?.first { $0["name"] as? String == "qa-1" }?["restart"] as? Bool,
            false, "dry-run saved nothing"
        )

        let enabled = try await run(harness, ["slots", "role", "restart", "qa-1", "--on"])
        XCTAssertEqual(enabled.exit, 0, enabled.stdoutText)
        XCTAssertEqual(
            (enabled.result["roles"] as? [[String: Any]])?.first { $0["name"] as? String == "qa-1" }?["restart"] as? Bool,
            true
        )

        let disabled = try await run(harness, ["slots", "role", "restart", "qa-1", "--off"])
        XCTAssertEqual(disabled.exit, 0, disabled.stdoutText)
        XCTAssertEqual(
            (disabled.result["roles"] as? [[String: Any]])?.first { $0["name"] as? String == "qa-1" }?["restart"] as? Bool,
            false
        )

        let missing = try await run(harness, ["slots", "role", "restart", "no-such", "--on"])
        XCTAssertEqual(missing.exit, 2)
        XCTAssertEqual(missing.code, "notFound")

        let neither = try await run(harness, ["slots", "role", "restart", "qa-1"])
        XCTAssertEqual(neither.exit, 2)
        XCTAssertEqual(neither.code, "usage")

        try await settleRunnerPlusQA(rig, harness)
        crashQA(rig)
        await rig.world.slots.tick()
        rig.world.clock += SlotController.restartBackoff
        await rig.world.slots.tick()
        XCTAssertEqual(rig.qa.status, "stopped", "with restart off, an unexpected stop stays stopped")
        _ = rig
    }

    func testUnexpectedStopRestartsAfterTheDocumentedBackoffWhileThePlanGivesASeat() async throws {
        let (rig, harness) = try await started()
        try await settleRunnerPlusQA(rig, harness)
        let enabled = try await run(harness, ["slots", "role", "restart", "qa-1", "--on"])
        XCTAssertEqual(enabled.exit, 0, enabled.stdoutText)
        try await observeRunning(rig)

        crashQA(rig)
        await rig.world.slots.tick()
        XCTAssertEqual(rig.qa.status, "stopped", "the restart waits for the documented backoff")
        let waiting = try await run(harness, ["slots"])
        XCTAssertEqual(waiting.exit, 0, waiting.stdoutText)
        let waitingVM = vm(waiting, named: "qa-1")
        XCTAssertEqual(waitingVM?["restart"] as? Bool, true)
        XCTAssertEqual(waitingVM?["state"] as? String, "stopped")
        XCTAssertEqual(waiting.result["state"] as? String, "pending")

        rig.world.clock += SlotController.restartBackoff
        await rig.world.slots.tick()
        XCTAssertTrue(rig.qa.status.hasPrefix("running"), "after the backoff the role is started again")
        XCTAssertLessThanOrEqual(rig.hostMacOSGuests, 2)
        await rig.world.slots.tick()
        let settled = try await run(harness, ["slots"])
        XCTAssertEqual(vm(settled, named: "qa-1")?["state"] as? String, "running")
        XCTAssertEqual(vm(settled, named: "qa-1")?["restartAttempts"] as? Int, 0)
    }

    func testARoleThePlanDoesNotGiveASeatIsNeverRestarted() async throws {
        let (rig, harness) = try await started()
        try await prepareRoles(harness)
        try rig.report(applied: 0, running: 0)
        let set = try await run(harness, ["slots", "set", "--pool", "0", "--vm", "qa-1"])
        XCTAssertEqual(set.exit, 0, set.stdoutText)
        try rig.poolApplies(running: 0)
        await rig.world.slots.tick()
        await rig.world.slots.tick()
        XCTAssertTrue(rig.qa.status.hasPrefix("running"), rig.qa.status)

        _ = try await run(harness, ["slots", "role", "restart", "ci-mac", "--on"])
        try await rig.world.manualMachines.start(ManualMachineID(library: rig.world.selectedLibrary, name: "ci-mac"))
        try await observeRunning(rig)
        XCTAssertEqual(rig.world.host.libraries[rig.world.selectedLibrary]?["ci-mac"], .running)

        crashCIMac(rig)
        await rig.world.slots.tick()
        rig.world.clock += SlotController.restartBackoff
        await rig.world.slots.tick()
        XCTAssertEqual(
            rig.world.host.libraries[rig.world.selectedLibrary]?["ci-mac"], .stopped,
            "a role with restart on is still left stopped when the plan gives it no seat"
        )
    }

    func testDryRunOffLeavesAPendingRestartInPlace() async throws {
        let (rig, harness) = try await started()
        try await settleRunnerPlusQA(rig, harness)
        _ = try await run(harness, ["slots", "role", "restart", "qa-1", "--on"])
        try await observeRunning(rig)

        crashQA(rig)
        await rig.world.slots.tick()
        let dry = try await run(harness, ["slots", "role", "restart", "qa-1", "--off", "--dry-run"])
        XCTAssertEqual(dry.exit, 0, dry.stdoutText)
        XCTAssertEqual(dry.result["dryRun"] as? Bool, true)
        let roles = try await run(harness, ["slots", "roles"])
        XCTAssertEqual(
            (roles.result["roles"] as? [[String: Any]])?.first { $0["name"] as? String == "qa-1" }?["restart"] as? Bool,
            true, "dry-run --off saved nothing"
        )

        rig.world.clock += SlotController.restartBackoff
        await rig.world.slots.tick()
        XCTAssertTrue(rig.qa.status.hasPrefix("running"), "dry-run --off does not cancel a pending restart")
    }

    func testARefusedStopDoesNotHideALaterUnexpectedStop() async throws {
        let (rig, harness) = try await started()
        try await settleRunnerPlusQA(rig, harness)
        _ = try await run(harness, ["slots", "role", "restart", "qa-1", "--on"])
        try await observeRunning(rig)

        rig.qa.stopExit = 10
        rig.qa.stopStops = false
        rig.qa.stopOutput = "BUSY: a session is active"
        let refused = try await run(harness, ["vm", "stop", "qa-1"])
        XCTAssertNotEqual(refused.exit, 0, refused.stdoutText)
        XCTAssertTrue(rig.qa.status.hasPrefix("running"), "a refused stop leaves the role running")
        rig.qa.stopExit = 0
        rig.qa.stopStops = true
        rig.qa.stopOutput = ""

        crashQA(rig)
        await rig.world.slots.tick()
        rig.world.clock += SlotController.restartBackoff
        await rig.world.slots.tick()
        XCTAssertTrue(rig.qa.status.hasPrefix("running"), "a refused stop does not hide a later unexpected stop")
    }

    func testStopsRequestedByVMStopASlotsSwitchOrADrainNeverRestart() async throws {
        let (rig, harness) = try await started()
        try await settleRunnerPlusQA(rig, harness)
        _ = try await run(harness, ["slots", "role", "restart", "qa-1", "--on"])
        try await observeRunning(rig)

        let stopped = try await run(harness, ["vm", "stop", "qa-1"])
        XCTAssertEqual(stopped.exit, 0, stopped.stdoutText)
        XCTAssertEqual(rig.qa.status, "stopped")
        await rig.world.slots.tick()
        rig.world.clock += SlotController.restartBackoff
        await rig.world.slots.tick()
        XCTAssertEqual(rig.qa.status, "stopped", "`vm stop` is a requested stop")

        try await rig.world.manualMachines.start(ManualMachineID(launcher: "qa-1"))
        try await observeRunning(rig)
        XCTAssertTrue(rig.qa.status.hasPrefix("running"))

        let switched = try await run(harness, ["slots", "switch", "qa-1", "pool"])
        XCTAssertEqual(switched.exit, 0, switched.stdoutText)
        await rig.world.slots.tick()
        XCTAssertEqual(rig.qa.status, "stopped")
        try rig.poolApplies(running: 2)
        await rig.world.slots.tick()
        rig.world.clock += SlotController.restartBackoff
        await rig.world.slots.tick()
        XCTAssertEqual(rig.qa.status, "stopped", "a slots switch that stops the role never restarts it")

        let back = try await run(harness, ["slots", "switch", "pool", "qa-1"])
        XCTAssertEqual(back.exit, 0, back.stdoutText)
        try rig.poolApplies(running: 1)
        await rig.world.slots.tick()
        await rig.world.slots.tick()
        XCTAssertTrue(rig.qa.status.hasPrefix("running"))
        try await observeRunning(rig)

        let drained = try await run(harness, ["slots", "drain"])
        XCTAssertEqual(drained.exit, 0, drained.stdoutText)
        try rig.poolApplies(running: 0)
        await rig.world.slots.tick()
        XCTAssertTrue(rig.qa.status.hasPrefix("running"), "slots drain leaves a role that still holds a seat")
        let vmStopped = try await run(harness, ["vm", "stop", "qa-1"])
        XCTAssertEqual(vmStopped.exit, 0, vmStopped.stdoutText)
        await rig.world.slots.tick()
        rig.world.clock += SlotController.restartBackoff
        await rig.world.slots.tick()
        XCTAssertEqual(rig.qa.status, "stopped", "a stop during drain is still a requested stop")
    }

    func testRestartsStopAfterTheDocumentedRetryLimitAndSlotsReportsBlocked() async throws {
        let (rig, harness) = try await started()
        try await settleRunnerPlusQA(rig, harness)
        _ = try await run(harness, ["slots", "role", "restart", "qa-1", "--on"])
        try await observeRunning(rig)

        rig.qa.startExit = 1
        rig.qa.startRuns = false
        rig.qa.startOutput = "guest panicked"
        crashQA(rig)

        for attempt in 1 ... SlotController.restartLimit {
            await rig.world.slots.tick()
            rig.world.clock += SlotController.restartBackoff
            await rig.world.slots.tick()
            XCTAssertEqual(rig.qa.status, "stopped", "attempt \(attempt) failed to start the guest")
        }

        await rig.world.slots.tick()
        rig.world.clock += SlotController.restartBackoff
        await rig.world.slots.tick()
        let blocked = try await run(harness, ["slots"])
        XCTAssertEqual(blocked.exit, 0, blocked.stdoutText)
        XCTAssertEqual(blocked.result["state"] as? String, "blocked")
        let block = try XCTUnwrap((blocked.result["blocked"] as? [[String: Any]])?.first { $0["vm"] as? String == "qa-1" })
        XCTAssertEqual(block["code"] as? String, "restartLimit")
        XCTAssertTrue((block["message"] as? String ?? "").contains("\(SlotController.restartLimit)"), block["message"] as? String ?? "")
        XCTAssertEqual(vm(blocked, named: "qa-1")?["restartAttempts"] as? Int, SlotController.restartLimit)
        XCTAssertEqual(rig.qa.status, "stopped")
        XCTAssertEqual(
            rig.world.launcher.ran.filter { $0 == "vm-launcher --vm qa-1 up" }.count,
            1 + SlotController.restartLimit,
            "the original start plus the retry limit; nothing is tried after that"
        )

        let events = try await harness.run(["events", "--type", "slotsRoleRestart", "--last", "20", "--duration", "0"])
        XCTAssertEqual(events.exit, 0, events.stdoutText)
        let outcomes = events.lines.compactMap { ($0["data"] as? [String: Any])?["outcome"] as? String }
        XCTAssertEqual(outcomes.filter { $0 == "failed" }.count, SlotController.restartLimit)
        XCTAssertEqual(outcomes.last, "blocked")
        XCTAssertEqual((events.lines.last?["data"] as? [String: Any])?["attempt"] as? String, "\(SlotController.restartLimit)")
    }

    func testARestartNeverExceedsTheTwoMacOSSeatsOrTheHostCapacity() async throws {
        let (rig, harness) = try await started()
        try await prepareRoles(harness)
        _ = try await run(harness, ["slots", "role", "restart", "qa-1", "--on"])
        _ = try await run(harness, ["slots", "role", "restart", "ci-mac", "--on"])
        let set = try await run(harness, ["slots", "set", "--pool", "0", "--vm", "qa-1", "--vm", "ci-mac"])
        XCTAssertEqual(set.exit, 0, set.stdoutText)
        try rig.poolApplies(running: 0)
        await rig.world.slots.tick()
        await rig.world.slots.tick()
        await rig.world.slots.tick()
        XCTAssertTrue(rig.qa.status.hasPrefix("running"))
        XCTAssertEqual(rig.world.host.libraries[rig.world.selectedLibrary]?["ci-mac"], .running)
        XCTAssertEqual(rig.hostMacOSGuests, 2)
        try await observeRunning(rig)

        crashQA(rig)
        rig.outsideGuests = 1
        await rig.world.slots.tick()
        rig.world.clock += SlotController.restartBackoff
        await rig.world.slots.tick()
        XCTAssertEqual(rig.qa.status, "stopped", "the restart waits while another macOS guest holds the seat")
        XCTAssertLessThanOrEqual(rig.hostMacOSGuests, 2)

        rig.outsideGuests = 0
        rig.world.manualAdmission.refusal = [.memoryPressure(.critical)]
        await rig.world.slots.tick()
        XCTAssertEqual(rig.qa.status, "stopped", "capacity refusal starts nothing")
        let refused = try await run(harness, ["slots"])
        XCTAssertEqual(
            (refused.result["blocked"] as? [[String: Any]])?.contains { $0["code"] as? String == "capacity" },
            true, refused.stdoutText
        )

        rig.world.manualAdmission.refusal = nil
        rig.world.clock += SlotController.restartBackoff
        await rig.world.slots.tick()
        XCTAssertTrue(rig.qa.status.hasPrefix("running"))
        XCTAssertLessThanOrEqual(rig.hostMacOSGuests, 2)
    }

    func testEachRestartAttemptAppearsInEvents() async throws {
        let (rig, harness) = try await started()
        try await settleRunnerPlusQA(rig, harness)
        _ = try await run(harness, ["slots", "role", "restart", "qa-1", "--on"])
        try await observeRunning(rig)

        crashQA(rig)
        await rig.world.slots.tick()
        rig.world.clock += SlotController.restartBackoff
        await rig.world.slots.tick()
        XCTAssertTrue(rig.qa.status.hasPrefix("running"))

        let events = try await harness.run(["events", "--type", "slotsRoleRestart", "--last", "20", "--duration", "0"])
        XCTAssertEqual(events.exit, 0, events.stdoutText)
        XCTAssertFalse(events.lines.isEmpty, events.stdoutText)
        let attempt = try XCTUnwrap(events.lines.last)
        XCTAssertEqual(attempt["type"] as? String, "slotsRoleRestart")
        XCTAssertNotNil(attempt["seq"] as? Int)
        let data = try XCTUnwrap(attempt["data"] as? [String: Any])
        XCTAssertEqual(data["name"] as? String, "qa-1")
        XCTAssertEqual(data["attempt"] as? String, "1")
        XCTAssertEqual(data["limit"] as? String, "\(SlotController.restartLimit)")
        XCTAssertEqual(data["outcome"] as? String, "started")
        _ = rig
    }

    func testSchemaDescribesTheRestartSettingAndTheHarnessValidatesRealReplies() async throws {
        let (rig, harness) = try await started()
        try await prepareRoles(harness)

        let schema = try await CLIBinaryHarness(binary: harness.binary).run(["schema"], socketPath: .some(nil))
        CLIEnvelope.assertValid(schema)
        let commands = try XCTUnwrap(schema.result["commands"] as? [[String: Any]])
        let byName = Dictionary(uniqueKeysWithValues: commands.compactMap { command -> (String, [String: Any])? in
            guard let name = (command["words"] as? [String])?.joined(separator: " ") else {
                return nil
            }
            return (name, command)
        })
        let restart = try XCTUnwrap(byName["slots role restart"])
        XCTAssertEqual(restart["writes"] as? Bool, true)
        let flags = Set((restart["flags"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String })
        XCTAssertTrue(flags.isSuperset(of: ["--on", "--off", "--dry-run", "--if-generation"]))
        let details = (restart["details"] as? String ?? "") + (restart["summary"] as? String ?? "")
        XCTAssertTrue(details.contains("\(Int(SlotController.restartBackoff))"), details)
        XCTAssertTrue(details.contains("\(SlotController.restartLimit)"), details)

        let slotsSchema = try XCTUnwrap(byName["slots"]?["resultSchema"] as? [String: Any])
        let rolesSchema = try XCTUnwrap(byName["slots roles"]?["resultSchema"] as? [String: Any])
        let restartSchema = try XCTUnwrap(restart["resultSchema"] as? [String: Any])
        let events = try XCTUnwrap(byName["events"])
        XCTAssertTrue((events["details"] as? String ?? "").contains("slotsRoleRestart"))

        func check(_ arguments: [String], command name: String, file: StaticString = #filePath, line: UInt = #line) async throws {
            let reply = try await run(harness, arguments, file: file, line: line)
            let command = try XCTUnwrap(byName[name], name, file: file, line: line)
            if reply.ok {
                let resultSchema = try XCTUnwrap(command["resultSchema"] as? [String: Any], name, file: file, line: line)
                ControlJSONSchemaCheck.assertValid(try XCTUnwrap(reply.json["result"]), schema: resultSchema, file: file, line: line)
            } else {
                let errorSchema = try XCTUnwrap(command["errorSchema"] as? [String: Any], name, file: file, line: line)
                ControlJSONSchemaCheck.assertValid(try XCTUnwrap(reply.json["error"]), schema: errorSchema, file: file, line: line)
            }
        }

        try await check(["slots", "roles"], command: "slots roles")
        try await check(["slots", "role", "restart", "qa-1", "--on"], command: "slots role restart")
        try await check(["slots", "role", "restart", "no-such", "--on"], command: "slots role restart")
        try await check(["slots"], command: "slots")
        let rolesReply = try await run(harness, ["slots", "roles"])
        ControlJSONSchemaCheck.assertValid(try XCTUnwrap(rolesReply.json["result"]), schema: rolesSchema)
        let slotsReply = try await run(harness, ["slots"])
        ControlJSONSchemaCheck.assertValid(try XCTUnwrap(slotsReply.json["result"]), schema: slotsSchema)
        let restartReply = try await run(harness, ["slots", "role", "restart", "qa-1", "--off"])
        ControlJSONSchemaCheck.assertValid(try XCTUnwrap(restartReply.json["result"]), schema: restartSchema)
        _ = rig
    }
}

@MainActor
extension CLIBinaryHarnessSlotsRestartTests {
    func testAPendingRestartDoesNotHideAnotherRoleThatStoppedOnItsOwn() async throws {
        let (rig, harness) = try await started()
        try await prepareRoles(harness)
        _ = try await run(harness, ["slots", "role", "restart", "qa-1", "--on"])
        let set = try await run(harness, ["slots", "set", "--pool", "0", "--vm", "qa-1", "--vm", "ci-mac"])
        XCTAssertEqual(set.exit, 0, set.stdoutText)
        try rig.poolApplies(running: 0)
        for _ in 0 ..< 3 {
            await rig.world.slots.tick()
        }
        try await observeRunning(rig)

        crashQA(rig)
        crashCIMac(rig)
        await rig.world.slots.tick()
        let status = try await run(harness, ["slots"])
        let notes = (status.result["notes"] as? [String] ?? []).joined(separator: " ")
        XCTAssertTrue(notes.contains("start ci-mac"), "ci-mac has no restart setting, so its stop is still reported: \(status.stdoutText)")
        XCTAssertFalse(notes.contains("start qa-1"), "qa-1 is covered by its pending restart: \(notes)")
    }

    func testAGuestThatBootsAndCrashesAgainStopsAtTheRetryLimitAndSlotsReportsBlocked() async throws {
        let (rig, harness) = try await started()
        try await settleRunnerPlusQA(rig, harness)
        _ = try await run(harness, ["slots", "role", "restart", "qa-1", "--on"])
        try await observeRunning(rig)

        for attempt in 1 ... SlotController.restartLimit {
            crashQA(rig)
            await rig.world.slots.tick()
            rig.world.clock += SlotController.restartBackoff
            await rig.world.slots.tick()
            XCTAssertTrue(rig.qa.status.hasPrefix("running"), "restart \(attempt) boots the guest")
            try await observeRunning(rig)
        }

        crashQA(rig)
        await rig.world.slots.tick()
        rig.world.clock += SlotController.restartBackoff
        await rig.world.slots.tick()
        XCTAssertEqual(rig.qa.status, "stopped", "a guest that keeps crashing is not started again after the limit")
        let blocked = try await run(harness, ["slots"])
        XCTAssertEqual(blocked.result["state"] as? String, "blocked", blocked.stdoutText)
        let block = try XCTUnwrap((blocked.result["blocked"] as? [[String: Any]])?.first { $0["vm"] as? String == "qa-1" })
        XCTAssertEqual(block["code"] as? String, "restartLimit")
        XCTAssertEqual(
            rig.world.launcher.ran.filter { $0 == "vm-launcher --vm qa-1 up" }.count,
            1 + SlotController.restartLimit,
            "the original start plus the retry limit; nothing is tried after that"
        )

        let events = try await harness.run(["events", "--type", "slotsRoleRestart", "--last", "20", "--duration", "0"])
        let outcomes = events.lines.compactMap { ($0["data"] as? [String: Any])?["outcome"] as? String }
        XCTAssertEqual(outcomes.filter { $0 == "started" }.count, SlotController.restartLimit)
        XCTAssertEqual(outcomes.last, "blocked")
    }

    func testAGuestThatStaysUpForTheStableWindowGetsItsRetriesBack() async throws {
        let (rig, harness) = try await started()
        try await settleRunnerPlusQA(rig, harness)
        _ = try await run(harness, ["slots", "role", "restart", "qa-1", "--on"])
        try await observeRunning(rig)

        for _ in 1 ... SlotController.restartLimit {
            crashQA(rig)
            await rig.world.slots.tick()
            rig.world.clock += SlotController.restartBackoff
            await rig.world.slots.tick()
            try await observeRunning(rig)
        }
        rig.world.clock += SlotController.restartStableWindow
        try await observeRunning(rig)

        crashQA(rig)
        await rig.world.slots.tick()
        rig.world.clock += SlotController.restartBackoff
        await rig.world.slots.tick()
        XCTAssertTrue(rig.qa.status.hasPrefix("running"), "a guest that stayed up for the window is restarted again")
        let settled = try await run(harness, ["slots"])
        XCTAssertNotEqual(settled.result["state"] as? String, "blocked", settled.stdoutText)
    }
}

@MainActor
private extension CLIBinaryHarnessSlotsRestartTests {
    func prepareRoles(_ harness: CLIBinaryHarness) async throws {
        for arguments in [
            ["slots", "role", "add", "qa-1", "--macos"],
            ["slots", "role", "add", "ci-mac"]
        ] {
            let reply = try await run(harness, arguments)
            XCTAssertEqual(reply.exit, 0, arguments.joined(separator: " "))
        }
    }

    func settleRunnerPlusQA(_ rig: SlotRig, _ harness: CLIBinaryHarness) async throws {
        try await prepareRoles(harness)
        try rig.report(applied: 0, running: 0)
        let set = try await run(harness, ["slots", "set", "--pool", "1", "--vm", "qa-1"])
        XCTAssertEqual(set.exit, 0, set.stdoutText)
        try rig.poolApplies(running: 1)
        await rig.world.slots.tick()
        await rig.world.slots.tick()
        XCTAssertTrue(rig.qa.status.hasPrefix("running"), rig.qa.status)
        let status = try await run(harness, ["slots"])
        XCTAssertEqual(status.result["state"] as? String, "settled", status.stdoutText)
    }

    /// Records that the role was seen running, so a later stop can be judged unexpected.
    func observeRunning(_ rig: SlotRig) async throws {
        await rig.world.slots.tick()
        _ = try await rig.run("slots")
    }

    func crashQA(_ rig: SlotRig) {
        rig.qa.status = "stopped"
        rig.syncLauncherGuest()
    }

    func crashCIMac(_ rig: SlotRig) {
        rig.world.host.libraries[rig.world.selectedLibrary]?["ci-mac"] = .stopped
        rig.world.host.running.removeAll { $0.name == "ci-mac" }
    }

    func vm(_ reply: CLIBinaryHarness.Reply, named name: String) -> [String: Any]? {
        ((reply.result["actual"] as? [String: Any])?["vms"] as? [[String: Any]])?.first { $0["name"] as? String == name }
    }
}
