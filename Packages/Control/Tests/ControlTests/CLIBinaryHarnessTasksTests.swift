import ControlProtocol
import Foundation
import GitHubDomain
import VirtualMachineDomain
import XCTest

/// Long-running operation status through the shipped `tartelet` binary.
@MainActor
final class CLIBinaryHarnessTasksTests: XCTestCase {
    private var rig: SlotRig?
    private var harness: CLIBinaryHarness?

    override func tearDown() async throws {
        rig?.world.stopPools()
        rig?.world.historyClient.delayNanoseconds = 0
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
        XCTAssertNotEqual(reply.exit, 69, "a running app never exits 69: \(arguments.joined(separator: " "))", file: file, line: line)
        return reply
    }

    func testPendingSlotsPoolAndHistoryImportReportAnOperationID() async throws {
        let (rig, harness) = try await started()
        try await prepareSlots(harness)

        let slotsPending = try await run(harness, ["slots", "use", "runner-plus-qa", "--wait", "1"])
        XCTAssertEqual(slotsPending.exit, 3, slotsPending.stdoutText)
        let slotsID = try pendingID(slotsPending)
        XCTAssertFalse(slotsID.isEmpty)

        try await finishSlots(rig)

        let startedPools = try await run(harness, ["pool", "start", "--wait", "5"])
        XCTAssertEqual(startedPools.exit, 0, startedPools.stdoutText)
        try await waitUntil { !rig.world.runners.running.isEmpty }
        let drainPending = try await run(harness, ["pool", "drain", "--wait", "1"])
        XCTAssertEqual(drainPending.exit, 3, drainPending.stdoutText)
        let drainID = try pendingID(drainPending)
        XCTAssertNotEqual(drainID, slotsID)

        rig.world.historyClient.tokenError = nil
        rig.world.historyClient.delayNanoseconds = 3_000_000_000
        let importPending = try await run(harness, ["history", "import", "--wait", "1"])
        XCTAssertEqual(importPending.exit, 3, importPending.stdoutText)
        let importID = try pendingID(importPending)
        XCTAssertNotEqual(importID, drainID)
        XCTAssertNotEqual(importPending.exit, 69)
    }

    func testTasksListsRunningOperationsWithIDKindStateAndStartTime() async throws {
        let (rig, harness) = try await started()
        try await prepareSlots(harness)

        let pending = try await run(harness, ["slots", "use", "runner-plus-qa", "--wait", "1"])
        XCTAssertEqual(pending.exit, 3, pending.stdoutText)
        let id = try pendingID(pending)

        let listed = try await run(harness, ["tasks"])
        XCTAssertEqual(listed.exit, 0, listed.stdoutText)
        let operations = try XCTUnwrap(listed.result["operations"] as? [[String: Any]], listed.stdoutText)
        let match = try XCTUnwrap(operations.first { $0["id"] as? String == id }, listed.stdoutText)
        XCTAssertEqual(match["kind"] as? String, "slots")
        XCTAssertEqual(match["state"] as? String, "running")
        XCTAssertNotNil(match["startedAt"] as? String)
        XCTAssertNil(match["outcome"], "a running operation has no outcome yet")
        XCTAssertTrue(operations.allSatisfy { $0["state"] as? String == "running" }, listed.stdoutText)

        _ = rig
    }

    func testTasksAllListsRecentFinishedOperationsWithOutcome() async throws {
        let (rig, harness) = try await started()
        try await prepareSlots(harness)

        let pending = try await run(harness, ["slots", "use", "runner-plus-qa", "--wait", "1"])
        let id = try pendingID(pending)
        try await finishSlots(rig)

        let runningOnly = try await run(harness, ["tasks"])
        XCTAssertEqual(runningOnly.exit, 0, runningOnly.stdoutText)
        let stillRunning = (runningOnly.result["operations"] as? [[String: Any]] ?? [])
        XCTAssertFalse(stillRunning.contains { $0["id"] as? String == id }, runningOnly.stdoutText)

        let all = try await run(harness, ["tasks", "--all"])
        XCTAssertEqual(all.exit, 0, all.stdoutText)
        let operations = try XCTUnwrap(all.result["operations"] as? [[String: Any]], all.stdoutText)
        let finished = try XCTUnwrap(operations.first { $0["id"] as? String == id }, all.stdoutText)
        XCTAssertEqual(finished["kind"] as? String, "slots")
        XCTAssertEqual(finished["state"] as? String, "finished")
        XCTAssertEqual(finished["outcome"] as? String, "succeeded")
        XCTAssertNotNil(finished["startedAt"] as? String)
        let finishedCount = operations.filter { $0["state"] as? String == "finished" }.count
        XCTAssertLessThanOrEqual(finishedCount, 20)
        XCTAssertEqual(all.result["finishedRetention"] as? Int, 20)
    }

    func testTasksStatusReturnsOneOperationAndUnknownIDIsAStructuredError() async throws {
        let (_, harness) = try await started()
        try await prepareSlots(harness)

        let pending = try await run(harness, ["slots", "use", "runner-plus-qa", "--wait", "1"])
        let id = try pendingID(pending)

        let status = try await run(harness, ["tasks", "status", id])
        XCTAssertEqual(status.exit, 0, status.stdoutText)
        XCTAssertEqual(status.result["id"] as? String, id)
        XCTAssertEqual(status.result["kind"] as? String, "slots")
        XCTAssertEqual(status.result["state"] as? String, "running")
        XCTAssertNotNil(status.result["startedAt"] as? String)

        let unknown = try await run(harness, ["tasks", "status", "no-such-operation"])
        XCTAssertEqual(unknown.exit, 2, unknown.stdoutText)
        XCTAssertEqual(unknown.code, "notFound")
        XCTAssertFalse((unknown.error?["message"] as? String ?? "").isEmpty)

        let missing = try await run(harness, ["tasks", "status"])
        XCTAssertEqual(missing.exit, 2, missing.stdoutText)
        XCTAssertEqual(missing.code, "usage")
    }

    func testListingTasksChangesNothing() async throws {
        let (rig, harness) = try await started()
        try await prepareSlots(harness)
        let pending = try await run(harness, ["slots", "use", "runner-plus-qa", "--wait", "1"])
        XCTAssertEqual(pending.exit, 3, pending.stdoutText)

        let beforeSlots = try await run(harness, ["slots"])
        let beforeStatus = try await run(harness, ["status"])
        let beforeHistory = try await run(harness, ["history"])
        let beforeVMs = try await run(harness, ["vm", "list"])
        let beforeGeneration = (beforeSlots.result["plan"] as? [String: Any])?["generation"] as? Int
        let beforeMacStarted = ((beforeStatus.result["pools"] as? [String: [String: Any]])?["macOS"])?["started"] as? Bool
        let beforeJobs = (beforeHistory.result["pools"] as? [String: [String: Any]])?["macOS"]?["jobs"] as? Int
        let beforeNames = (beforeVMs.result["machines"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }

        let listed = try await run(harness, ["tasks"])
        XCTAssertEqual(listed.exit, 0, listed.stdoutText)
        let all = try await run(harness, ["tasks", "--all"])
        XCTAssertEqual(all.exit, 0, all.stdoutText)
        if let id = (listed.result["operations"] as? [[String: Any]])?.first?["id"] as? String {
            let status = try await run(harness, ["tasks", "status", id])
            XCTAssertEqual(status.exit, 0, status.stdoutText)
        }

        let afterSlots = try await run(harness, ["slots"])
        let afterStatus = try await run(harness, ["status"])
        let afterHistory = try await run(harness, ["history"])
        let afterVMs = try await run(harness, ["vm", "list"])
        XCTAssertEqual((afterSlots.result["plan"] as? [String: Any])?["generation"] as? Int, beforeGeneration)
        XCTAssertEqual(afterSlots.result["state"] as? String, beforeSlots.result["state"] as? String)
        XCTAssertEqual(
            ((afterStatus.result["pools"] as? [String: [String: Any]])?["macOS"])?["started"] as? Bool,
            beforeMacStarted
        )
        XCTAssertEqual((afterHistory.result["pools"] as? [String: [String: Any]])?["macOS"]?["jobs"] as? Int, beforeJobs)
        XCTAssertEqual(
            (afterVMs.result["machines"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String },
            beforeNames
        )
        XCTAssertEqual(rig.world.settings[pool: .macOS, \.numberOfVirtualMachines], 1)
    }

    func testTasksSchemaContractsClosedAppAndRealReplies() async throws {
        let binary = try CLIBinaryHarness.requireBinary()
        let missing = CLIBinaryHarness(binary: binary, socketPath: "/tmp/tt-tasks-missing-\(UUID().uuidString.prefix(8)).sock")
        for arguments in [["tasks"], ["tasks", "--all"], ["tasks", "status", "no-such-operation"]] {
            let reply = try await missing.run(arguments)
            CLIEnvelope.assertValid(reply)
            XCTAssertEqual(reply.exit, 69, arguments.joined(separator: " "))
            XCTAssertEqual(reply.code, "not-running")
        }

        let schema = try await CLIBinaryHarness(binary: binary).run(["schema"], socketPath: .some(nil))
        CLIEnvelope.assertValid(schema)
        let commands = try XCTUnwrap(schema.result["commands"] as? [[String: Any]])
        let envelope = try XCTUnwrap(schema.result["envelope"] as? [String: Any])
        let byName = Dictionary(uniqueKeysWithValues: commands.compactMap { command -> (String, [String: Any])? in
            guard let name = (command["words"] as? [String])?.joined(separator: " ") else {
                return nil
            }
            return (name, command)
        })
        let tasks = try XCTUnwrap(byName["tasks"])
        XCTAssertEqual(tasks["writes"] as? Bool, false)
        let flags = Set((tasks["flags"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String })
        XCTAssertTrue(flags.contains("--all"))
        let details = tasks["details"] as? String ?? ""
        XCTAssertTrue(details.contains("20"), details)
        XCTAssertNotNil(byName["tasks status"])
        XCTAssertEqual(byName["tasks status"]?["arguments"] as? [String], ["ID"])
        XCTAssertEqual(byName["tasks"]?["cliOnly"] as? Bool, false)
        XCTAssertNotNil(byName["history import"]?["flags"])
        let importFlags = Set((byName["history import"]?["flags"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String })
        XCTAssertTrue(importFlags.contains("--wait"))

        let (rig, harness) = try await started()
        try await prepareSlots(harness)
        let pending = try await run(harness, ["slots", "use", "runner-plus-qa", "--wait", "1"])
        let id = try pendingID(pending)

        func check(_ arguments: [String], command name: String) async throws {
            let reply = try await run(harness, arguments)
            ControlJSONSchemaCheck.assertValid(reply.json, schema: envelope)
            let command = try XCTUnwrap(byName[name], name)
            if reply.ok {
                let resultSchema = try XCTUnwrap(command["resultSchema"] as? [String: Any], name)
                ControlJSONSchemaCheck.assertValid(try XCTUnwrap(reply.json["result"]), schema: resultSchema)
            } else {
                let errorSchema = try XCTUnwrap(command["errorSchema"] as? [String: Any], name)
                ControlJSONSchemaCheck.assertValid(try XCTUnwrap(reply.json["error"]), schema: errorSchema)
            }
        }

        try await check(["tasks"], command: "tasks")
        try await check(["tasks", "--all"], command: "tasks")
        try await check(["tasks", "--nope"], command: "tasks")
        try await check(["tasks", "status", id], command: "tasks status")
        try await check(["tasks", "status", "no-such-operation"], command: "tasks status")
        try await check(["slots", "use", "runner-plus-qa", "--wait", "1"], command: "slots use")
        ControlJSONSchemaCheck.assertValid(pending.json["error"] as Any, schema: try XCTUnwrap(byName["slots use"]?["errorSchema"] as? [String: Any]))

        _ = rig
    }

    private func pendingID(_ reply: CLIBinaryHarness.Reply, file: StaticString = #filePath, line: UInt = #line) throws -> String {
        if let id = reply.result["id"] as? String, !id.isEmpty {
            return id
        }
        if let id = reply.error?["id"] as? String, !id.isEmpty {
            return id
        }
        XCTFail("pending reply reports an operation id: \(reply.stdoutText)", file: file, line: line)
        throw NSError(domain: "CLIBinaryHarnessTasksTests", code: 1)
    }

    private func prepareSlots(_ harness: CLIBinaryHarness) async throws {
        guard let rig else {
            return XCTFail("slots rig is not running")
        }
        rig.world.settings[pool: .macOS, \.virtualMachine] = .virtualMachine("mac-template")
        rig.world.settings[pool: .linux, \.virtualMachine] = .virtualMachine("linux-template")
        try rig.report(applied: 0, running: 0)
        for arguments in [
            ["slots", "role", "add", "qa-1", "--macos"],
            ["slots", "role", "add", "ci-mac"],
            ["slots", "preset", "save", "two-runners", "--pool", "2"],
            ["slots", "preset", "save", "runner-plus-qa", "--pool", "1", "--vm", "qa-1"],
            ["slots", "use", "two-runners"]
        ] {
            let reply = try await run(harness, arguments)
            XCTAssertEqual(reply.exit, 0, arguments.joined(separator: " "))
        }
        try rig.poolApplies(running: 2)
        await rig.world.slots.tick()
        let status = try await run(harness, ["slots"])
        XCTAssertEqual(status.result["state"] as? String, "settled", status.stdoutText)
    }

    private func finishSlots(_ rig: SlotRig) async throws {
        try rig.poolApplies(running: 1)
        await rig.world.slots.tick()
        await rig.world.slots.tick()
    }

    private func waitUntil(_ condition: @escaping () -> Bool) async throws {
        for _ in 0 ..< 200 {
            if condition() {
                return
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("timed out")
    }
}
