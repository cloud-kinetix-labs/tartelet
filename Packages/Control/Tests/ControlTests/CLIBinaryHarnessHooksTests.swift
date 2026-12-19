import ControlProtocol
import Darwin
import Foundation
import VirtualMachineDomain
import XCTest

/// Host lifecycle hooks through the shipped `tartelet` binary.
@MainActor
final class CLIBinaryHarnessHooksTests: XCTestCase {
    private var rig: SlotRig?
    private var harness: CLIBinaryHarness?
    private let planted = "planted-secret-HOOKS-69-never-pass"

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

    func testHooksListSetRemoveAndUnknownEvent() async throws {
        let (_, harness) = try await started()

        let empty = try await run(harness, ["hooks", "list"])
        XCTAssertEqual(empty.exit, 0, empty.stdoutText)
        XCTAssertEqual((empty.result["hooks"] as? [Any])?.count, 0)

        let saved = try await run(harness, ["hooks", "set", "poolStarted", "echo pool-started"])
        XCTAssertEqual(saved.exit, 0, saved.stdoutText)
        XCTAssertEqual(saved.result["event"] as? String, "poolStarted")
        XCTAssertEqual(saved.result["command"] as? String, "echo pool-started")

        let listed = try await run(harness, ["hooks", "list"])
        XCTAssertEqual(listed.exit, 0, listed.stdoutText)
        let hooks = try XCTUnwrap(listed.result["hooks"] as? [[String: Any]])
        XCTAssertEqual(hooks.count, 1)
        XCTAssertEqual(hooks[0]["event"] as? String, "poolStarted")
        XCTAssertEqual(hooks[0]["command"] as? String, "echo pool-started")
        XCTAssertTrue(hooks[0]["lastResult"] == nil || hooks[0]["lastResult"] is NSNull)

        let unknown = try await run(harness, ["hooks", "set", "notAnEvent", "true"])
        XCTAssertTrue([1, 2].contains(Int(unknown.exit)), unknown.stdoutText)
        XCTAssertEqual(unknown.json["ok"] as? Bool, false)

        let removed = try await run(harness, ["hooks", "remove", "poolStarted"])
        XCTAssertEqual(removed.exit, 0, removed.stdoutText)
        let missing = try await run(harness, ["hooks", "remove", "poolStarted"])
        XCTAssertEqual(missing.exit, 0, missing.stdoutText)
        let after = try await run(harness, ["hooks", "list"])
        XCTAssertEqual((after.result["hooks"] as? [Any])?.count, 0)
    }

    func testHooksTestRunsNowAndReportsExitCodeAndOutput() async throws {
        let (_, harness) = try await started()
        let marker = FileManager.default.temporaryDirectory.appending(path: "hook-test-\(UUID().uuidString).txt")
        defer { try? FileManager.default.removeItem(at: marker) }

        let unset = try await run(harness, ["hooks", "test", "poolStarted"])
        XCTAssertEqual(unset.exit, 1, unset.stdoutText)

        let command = "printf 'hook-out\\n'; printf 'hook-err\\n' >&2; echo ran > '\(marker.path)'; exit 7"
        let saved = try await run(harness, ["hooks", "set", "poolStarted", command])
        XCTAssertEqual(saved.exit, 0, saved.stdoutText)

        let tested = try await run(harness, ["hooks", "test", "poolStarted"])
        XCTAssertEqual(tested.exit, 0, tested.stdoutText)
        XCTAssertEqual(tested.result["event"] as? String, "poolStarted")
        XCTAssertEqual(tested.result["exit"] as? Int, 7)
        let output = tested.result["output"] as? String ?? ""
        XCTAssertTrue(output.contains("hook-out"), output)
        XCTAssertTrue(output.contains("hook-err"), output)
        XCTAssertNotNil(tested.result["durationMs"] as? Int)
        XCTAssertEqual(try String(contentsOf: marker, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines), "ran")

        let listed = try await run(harness, ["hooks", "list"])
        let last = try XCTUnwrap((listed.result["hooks"] as? [[String: Any]])?.first?["lastResult"] as? [String: Any])
        XCTAssertEqual(last["exit"] as? Int, 7)
        XCTAssertNotNil(last["durationMs"] as? Int)
    }

    func testHookRunsOnPoolStartAndFailureDoesNotChangePoolBehaviour() async throws {
        let (rig, harness) = try await started()
        let marker = FileManager.default.temporaryDirectory.appending(path: "hook-pool-\(UUID().uuidString).txt")
        defer { try? FileManager.default.removeItem(at: marker) }

        let command = "echo \"$TARTELET_HOOK_EVENT $TARTELET_HOOK_POOL\" > '\(marker.path)'; exit 9"
        let saved = try await run(harness, ["hooks", "set", "poolStarted", command])
        XCTAssertEqual(saved.exit, 0, saved.stdoutText)

        let started = try await run(harness, ["pool", "start"])
        XCTAssertEqual(started.exit, 0, started.stdoutText)
        try await waitUntil { rig.world.pools.isAnyStarted }
        try await waitUntil(timeout: 8) {
            (try? String(contentsOf: marker, encoding: .utf8))?.contains("poolStarted") == true
        }
        let written = try String(contentsOf: marker, encoding: .utf8)
        XCTAssertTrue(written.contains("poolStarted"), written)

        let status = try await run(harness, ["status"])
        XCTAssertEqual(((status.result["pools"] as? [String: [String: Any]])?["macOS"])?["started"] as? Bool, true)
        XCTAssertEqual(((status.result["pools"] as? [String: [String: Any]])?["linux"])?["started"] as? Bool, true)

        try await waitUntil(timeout: 8) {
            let listed = try? await harness.run(["hooks", "list"])
            let last = (listed?.result["hooks"] as? [[String: Any]])?.first?["lastResult"] as? [String: Any]
            return last?["exit"] as? Int == 9
        }

        let stoppedMarker = FileManager.default.temporaryDirectory.appending(path: "hook-pool-stop-\(UUID().uuidString).txt")
        defer { try? FileManager.default.removeItem(at: stoppedMarker) }
        let stopHook = try await run(harness, ["hooks", "set", "poolStopped", "echo poolStopped > '\(stoppedMarker.path)'; exit 8"])
        XCTAssertEqual(stopHook.exit, 0, stopHook.stdoutText)
        let stopped = try await run(harness, ["pool", "stop"])
        XCTAssertEqual(stopped.exit, 0, stopped.stdoutText)
        try await waitUntil(timeout: 8) {
            (try? String(contentsOf: stoppedMarker, encoding: .utf8))?.contains("poolStopped") == true
        }
        let afterStop = try await run(harness, ["status"])
        XCTAssertEqual(((afterStop.result["pools"] as? [String: [String: Any]])?["macOS"])?["started"] as? Bool, false)
    }

    func testHookIsStoppedAfterTheDocumentedTimeLimit() async throws {
        let (_, harness) = try await started()
        var timed = harness
        timed.timeout = 60
        let marker = FileManager.default.temporaryDirectory.appending(path: "hook-timeout-\(UUID().uuidString).txt")
        defer { try? FileManager.default.removeItem(at: marker) }

        let pidFile = FileManager.default.temporaryDirectory.appending(path: "hook-timeout-pid-\(UUID().uuidString).txt")
        defer { try? FileManager.default.removeItem(at: pidFile) }
        let command = "echo $$ > '\(pidFile.path)'; sleep 90; echo survived > '\(marker.path)'"
        let saved = try await run(timed, ["hooks", "set", "poolStopped", command])
        XCTAssertEqual(saved.exit, 0, saved.stdoutText)

        let startedAt = Date()
        let tested = try await run(timed, ["hooks", "test", "poolStopped"])
        let elapsed = Date().timeIntervalSince(startedAt)
        XCTAssertEqual(tested.exit, 0, tested.stdoutText)
        XCTAssertEqual(tested.result["timedOut"] as? Bool, true)
        XCTAssertNotEqual(tested.result["exit"] as? Int, 0)
        XCTAssertLessThan(elapsed, TimeInterval(ControlCommands.hookTimeLimitSeconds + 15), "hook test ended after the documented limit")
        XCTAssertGreaterThanOrEqual(elapsed, TimeInterval(ControlCommands.hookTimeLimitSeconds) - 2)
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path), "a timed-out hook must not keep running")
        let leader = Int32((try String(contentsOf: pidFile, encoding: .utf8)).trimmingCharacters(in: .whitespacesAndNewlines))
        let group = try XCTUnwrap(leader)
        XCTAssertEqual(kill(group, 0), -1, "the timed-out hook process must be gone")
        XCTAssertEqual(kill(-group, 0), -1, "the timed-out hook process group must be gone")
    }

    func testHookRunsAppearInEventsWithTypeExitAndDuration() async throws {
        let (_, harness) = try await started()
        let saved = try await run(harness, ["hooks", "set", "poolStarted", "exit 4"])
        XCTAssertEqual(saved.exit, 0, saved.stdoutText)
        let tested = try await run(harness, ["hooks", "test", "poolStarted"])
        XCTAssertEqual(tested.exit, 0, tested.stdoutText)

        let events = try await harness.run(["events", "--type", "hookRan", "--last", "5", "--duration", "0"])
        XCTAssertEqual(events.exit, 0, events.stdoutText)
        let line = try XCTUnwrap(events.lines.last, events.stdoutText)
        XCTAssertEqual(line["type"] as? String, "hookRan")
        let data = try XCTUnwrap(line["data"] as? [String: Any])
        XCTAssertEqual(data["event"] as? String, "poolStarted")
        XCTAssertEqual(data["exit"] as? String, "4")
        XCTAssertNotNil(data["durationMs"] as? String)
    }

    func testSecretsAreNeverPassedToHooks() async throws {
        let (rig, harness) = try await started()
        rig.world.ssh[.macOS]?.password = planted
        rig.world.ssh[.linux]?.password = planted
        rig.world.gitHub.privateKey = Data(planted.utf8)
        setenv("TARTELET_PLANTED_SECRET", planted, 1)
        defer { unsetenv("TARTELET_PLANTED_SECRET") }
        let dump = FileManager.default.temporaryDirectory.appending(path: "hook-env-\(UUID().uuidString).txt")
        defer { try? FileManager.default.removeItem(at: dump) }

        let command = "env > '\(dump.path)'; printf '%s\\n' \"$TARTELET_HOOK_EVENT\""
        let saved = try await run(harness, ["hooks", "set", "poolStarted", command])
        XCTAssertEqual(saved.exit, 0, saved.stdoutText)
        let tested = try await run(harness, ["hooks", "test", "poolStarted"])
        XCTAssertEqual(tested.exit, 0, tested.stdoutText)
        XCTAssertFalse(tested.stdoutText.contains(planted), tested.stdoutText)
        XCTAssertFalse((tested.result["output"] as? String ?? "").contains(planted))

        let environment = try String(contentsOf: dump, encoding: .utf8)
        XCTAssertFalse(environment.contains(planted), environment)
        XCTAssertTrue(environment.contains("TARTELET_HOOK_EVENT=poolStarted"), environment)
        XCTAssertFalse(environment.contains("TARTELET_PLANTED_SECRET"), "hooks do not inherit the app environment")
    }

    func testSlotsSettledAndBlockedHooksRunWithoutChangingSlots() async throws {
        let (rig, harness) = try await started()
        let settled = FileManager.default.temporaryDirectory.appending(path: "hook-settled-\(UUID().uuidString).txt")
        let blocked = FileManager.default.temporaryDirectory.appending(path: "hook-blocked-\(UUID().uuidString).txt")
        defer {
            try? FileManager.default.removeItem(at: settled)
            try? FileManager.default.removeItem(at: blocked)
        }

        let settledHook = try await run(harness, ["hooks", "set", "slotsGenerationSettled", "echo settled > '\(settled.path)'; exit 3"])
        XCTAssertEqual(settledHook.exit, 0, settledHook.stdoutText)

        try await Task.sleep(for: .milliseconds(300))
        try await rig.standardSetup()
        try await waitUntil(timeout: 12) { FileManager.default.fileExists(atPath: settled.path) }
        let slots = try await run(harness, ["slots"])
        XCTAssertEqual(slots.exit, 0, slots.stdoutText)
        XCTAssertEqual(slots.result["state"] as? String, "settled")

        let blockedHook = try await run(harness, ["hooks", "set", "slotsGenerationBlocked", "echo blocked > '\(blocked.path)'; exit 5"])
        XCTAssertEqual(blockedHook.exit, 0, blockedHook.stdoutText)
        let previous = try XCTUnwrap((slots.result["plan"] as? [String: Any])?["generation"] as? Int)
        let blockedWrite = try await run(harness, ["slots", "set", "--pool", "1", "--vm", "qa-1"])
        XCTAssertEqual(blockedWrite.exit, 0, blockedWrite.stdoutText)
        try rig.report(applied: previous, running: 2, age: 180)
        try await waitUntil(timeout: 12) {
            let current = try? await harness.run(["slots"])
            return current?.result["state"] as? String == "blocked"
                && FileManager.default.fileExists(atPath: blocked.path)
        }
        let after = try await run(harness, ["slots"])
        XCTAssertEqual(after.result["state"] as? String, "blocked")
        XCTAssertEqual(
            (after.result["plan"] as? [String: Any])?["generation"] as? Int,
            (blockedWrite.result["plan"] as? [String: Any])?["generation"] as? Int
        )
    }

    func testRunnerFinishedHookRunsWhenAGuestExits() async throws {
        let (rig, harness) = try await started()
        let marker = FileManager.default.temporaryDirectory.appending(path: "hook-runner-\(UUID().uuidString).txt")
        defer { try? FileManager.default.removeItem(at: marker) }

        let saved = try await run(harness, ["hooks", "set", "runnerFinished", "echo \"$TARTELET_HOOK_EVENT\" > '\(marker.path)'"])
        XCTAssertEqual(saved.exit, 0, saved.stdoutText)
        let started = try await run(harness, ["pool", "start"])
        XCTAssertEqual(started.exit, 0, started.stdoutText)
        try await waitUntil { !rig.world.runners.running.isEmpty }
        rig.world.runners.finishAll()
        try await waitUntil(timeout: 8) {
            (try? String(contentsOf: marker, encoding: .utf8))?.contains("runnerFinished") == true
        }
        XCTAssertTrue(rig.world.pools.isAnyStarted, "a finishing runner does not stop the pool")
    }

    func testHooksCommandsExit69WhenTheAppIsClosed() async throws {
        let binary = try CLIBinaryHarness.requireBinary()
        let missing = CLIBinaryHarness(binary: binary, socketPath: "/tmp/tt-hooks-missing-\(UUID().uuidString.prefix(8)).sock")
        for arguments in [
            ["hooks", "list"],
            ["hooks", "set", "poolStarted", "true"],
            ["hooks", "remove", "poolStarted"],
            ["hooks", "test", "poolStarted"]
        ] {
            let reply = try await missing.run(arguments)
            CLIEnvelope.assertValid(reply)
            XCTAssertEqual(reply.exit, 69, arguments.joined(separator: " "))
            XCTAssertNotEqual(reply.exit, 0)
        }
    }

    func testSchemaDescribesHooksAndHarnessValidatesReplies() async throws {
        let binary = try CLIBinaryHarness.requireBinary()
        let schema = try await CLIBinaryHarness(binary: binary).run(["schema"], socketPath: .some(nil))
        CLIEnvelope.assertValid(schema)
        let commands = try XCTUnwrap(schema.result["commands"] as? [[String: Any]])
        let byName = Dictionary(uniqueKeysWithValues: commands.compactMap { command -> (String, [String: Any])? in
            guard let name = (command["words"] as? [String])?.joined(separator: " ") else {
                return nil
            }
            return (name, command)
        })
        for name in ["hooks list", "hooks set", "hooks remove", "hooks test"] {
            let command = try XCTUnwrap(byName[name], name)
            XCTAssertNotNil(command["resultSchema"] as? [String: Any], name)
            XCTAssertNotNil(command["errorSchema"] as? [String: Any], name)
            let details = (command["details"] as? String ?? "") + (command["summary"] as? String ?? "")
            if name == "hooks test" || name == "hooks set" {
                XCTAssertTrue(details.contains(String(ControlCommands.hookTimeLimitSeconds)), details)
            }
        }
        let eventDetails = try XCTUnwrap(byName["events"])["details"] as? String ?? ""
        XCTAssertTrue(eventDetails.contains("hookRan"), eventDetails)
        XCTAssertTrue(eventDetails.contains("runnerFinished") || eventDetails.contains("slotsGenerationBlocked"), eventDetails)

        let (_, harness) = try await started()
        try await assertHooksSchemas(harness, byName: byName)
    }

    private func assertHooksSchemas(_ harness: CLIBinaryHarness, byName: [String: [String: Any]]) async throws {
        for (arguments, name) in [
            (["hooks", "list"], "hooks list"),
            (["hooks", "set", "poolStarted", "true"], "hooks set"),
            (["hooks", "set", "notAnEvent", "true"], "hooks set"),
            (["hooks", "test", "poolStarted"], "hooks test"),
            (["hooks", "list"], "hooks list"),
            (["hooks", "remove", "poolStarted"], "hooks remove"),
            (["hooks", "list", "--nope"], "hooks list")
        ] as [([String], String)] {
            let reply = try await harness.run(arguments)
            CLIEnvelope.assertValid(reply)
            XCTAssertEqual(reply.exit, reply.envelopeExit, reply.stdoutText)
            let command = try XCTUnwrap(byName[name])
            if reply.ok {
                ControlJSONSchemaCheck.assertValid(reply.json["result"] as Any, schema: try XCTUnwrap(command["resultSchema"] as? [String: Any]))
            } else {
                ControlJSONSchemaCheck.assertValid(reply.json["error"] as Any, schema: try XCTUnwrap(command["errorSchema"] as? [String: Any]))
            }
        }
    }
}

private extension XCTestCase {
    func waitUntil(timeout: TimeInterval = 5, file: StaticString = #filePath, line: UInt = #line, _ condition: @escaping () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() {
                return
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTFail("condition not met", file: file, line: line)
    }

    func waitUntil(timeout: TimeInterval = 5, file: StaticString = #filePath, line: UInt = #line, _ condition: @escaping () async -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if await condition() {
                return
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTFail("condition not met", file: file, line: line)
    }
}
