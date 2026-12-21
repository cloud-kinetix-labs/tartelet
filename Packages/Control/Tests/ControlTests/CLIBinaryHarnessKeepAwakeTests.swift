import ControlProtocol
import Foundation
import VirtualMachineDomain
import XCTest

/// Keep-awake setting, hold and status through the shipped `tartelet` binary.
@MainActor
final class CLIBinaryHarnessKeepAwakeTests: XCTestCase {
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

    func testKeepAwakeSettingIsReadableWritableAndDryRunSavesNothing() async throws {
        let (rig, harness) = try await started()

        let initial = try await run(harness, ["settings", "get", "keepAwake"])
        XCTAssertEqual(initial.exit, 0, initial.stdoutText)
        XCTAssertEqual((initial.result["settings"] as? [String: Any])?["keepAwake"] as? Bool, false)

        let dry = try await run(harness, ["settings", "set", "keepAwake", "true", "--dry-run"])
        XCTAssertEqual(dry.exit, 0, dry.stdoutText)
        XCTAssertEqual(dry.result["dryRun"] as? Bool, true)
        XCTAssertEqual(dry.result["changed"] as? Bool, true)
        let diff = try XCTUnwrap(dry.result["diff"] as? [[String: Any]])
        XCTAssertEqual(diff.count, 1)
        XCTAssertEqual(diff[0]["key"] as? String, "keepAwake")
        XCTAssertEqual(diff[0]["old"] as? Bool, false)
        XCTAssertEqual(diff[0]["new"] as? Bool, true)
        XCTAssertFalse(rig.world.settings.keepAwake, "dry-run saved nothing")

        let saved = try await run(harness, ["settings", "set", "keepAwake", "true"])
        XCTAssertEqual(saved.exit, 0, saved.stdoutText)
        XCTAssertEqual((saved.result["settings"] as? [String: Any])?["keepAwake"] as? Bool, true)
        XCTAssertTrue(rig.world.settings.keepAwake)

        let got = try await run(harness, ["settings", "get", "keepAwake"])
        XCTAssertEqual((got.result["settings"] as? [String: Any])?["keepAwake"] as? Bool, true)

        let invalid = try await run(harness, ["settings", "set", "keepAwake", "yes"])
        XCTAssertEqual(invalid.exit, 2)
        XCTAssertEqual(invalid.code, "invalidValue")
        XCTAssertTrue(rig.world.settings.keepAwake)
    }

    func testKeepAwakeOnHoldsTheMacWhileAPoolRunsAndReleasesWhenItStops() async throws {
        let (rig, harness) = try await started()
        let enabled = try await run(harness, ["settings", "set", "keepAwake", "true"])
        XCTAssertEqual(enabled.exit, 0, enabled.stdoutText)

        let idle = try await run(harness, ["status"])
        XCTAssertEqual(idle.result["keepAwakeHold"] as? Bool, false)
        XCTAssertFalse(Self.macHoldsKeepAwakeAssertion())

        let startedPools = try await run(harness, ["pool", "start"])
        XCTAssertEqual(startedPools.exit, 0, startedPools.stdoutText)
        try await waitUntil { rig.world.pools.isAnyStarted }

        let holding = try await run(harness, ["status"])
        XCTAssertEqual(holding.result["keepAwakeHold"] as? Bool, true)
        XCTAssertTrue(Self.macHoldsKeepAwakeAssertion(), "idle system sleep is held while a pool is running")

        try await waitUntil { !rig.world.runners.running.isEmpty }
        let drained = try await run(harness, ["pool", "drain"])
        XCTAssertEqual(drained.exit, 0, drained.stdoutText)
        let draining = try await run(harness, ["status"])
        XCTAssertEqual(draining.result["keepAwakeHold"] as? Bool, true, "a draining pool is still running")
        XCTAssertTrue(Self.macHoldsKeepAwakeAssertion())

        rig.world.runners.finishAll()
        try await waitUntil { !rig.world.pools.isAnyStarted }
        let released = try await run(harness, ["status"])
        XCTAssertEqual(released.result["keepAwakeHold"] as? Bool, false)
        XCTAssertFalse(Self.macHoldsKeepAwakeAssertion())

        let startedAgain = try await run(harness, ["pool", "start"])
        XCTAssertEqual(startedAgain.exit, 0, startedAgain.stdoutText)
        try await waitUntil { rig.world.pools.isAnyStarted }
        let holdingAgain = try await run(harness, ["status"])
        XCTAssertEqual(holdingAgain.result["keepAwakeHold"] as? Bool, true)

        let stopped = try await run(harness, ["pool", "stop"])
        XCTAssertEqual(stopped.exit, 0, stopped.stdoutText)
        try await waitUntil { !rig.world.pools.isAnyStarted }
        let afterStop = try await run(harness, ["status"])
        XCTAssertEqual(afterStop.result["keepAwakeHold"] as? Bool, false)
        XCTAssertFalse(Self.macHoldsKeepAwakeAssertion())
    }

    func testKeepAwakeOffNeverHoldsTheMac() async throws {
        let (rig, harness) = try await started()
        XCTAssertFalse(rig.world.settings.keepAwake)

        let startedPools = try await run(harness, ["pool", "start"])
        XCTAssertEqual(startedPools.exit, 0, startedPools.stdoutText)
        try await waitUntil { rig.world.pools.isAnyStarted }
        let status = try await run(harness, ["status"])
        XCTAssertEqual(status.result["keepAwakeHold"] as? Bool, false)
        XCTAssertFalse(Self.macHoldsKeepAwakeAssertion(), "the setting off never holds the Mac awake")

        let tagged = try await run(harness, ["slots", "role", "add", "ci-mac"])
        XCTAssertEqual(tagged.exit, 0, tagged.stdoutText)
        let startedRole = try await run(harness, ["vm", "start", "ci-mac"])
        XCTAssertEqual(startedRole.exit, 0, startedRole.stdoutText)
        let withRole = try await run(harness, ["status"])
        XCTAssertEqual(withRole.result["keepAwakeHold"] as? Bool, false)
        XCTAssertFalse(Self.macHoldsKeepAwakeAssertion())
    }

    func testKeepAwakeHoldsWhileARoleVMRunsAndIgnoresAnUntaggedManualVM() async throws {
        let (rig, harness) = try await started()
        let enabled = try await run(harness, ["settings", "set", "keepAwake", "true"])
        XCTAssertEqual(enabled.exit, 0, enabled.stdoutText)

        let startedUntagged = try await run(harness, ["vm", "start", "ci-mac"])
        XCTAssertEqual(startedUntagged.exit, 0, startedUntagged.stdoutText)
        let untagged = try await run(harness, ["status"])
        XCTAssertEqual(untagged.result["keepAwakeHold"] as? Bool, false, "an untagged manual VM does not hold the Mac")
        XCTAssertFalse(Self.macHoldsKeepAwakeAssertion())

        let stoppedUntagged = try await run(harness, ["vm", "stop", "ci-mac"])
        XCTAssertEqual(stoppedUntagged.exit, 0, stoppedUntagged.stdoutText)
        let tagged = try await run(harness, ["slots", "role", "add", "ci-mac"])
        XCTAssertEqual(tagged.exit, 0, tagged.stdoutText)
        let startedRole = try await run(harness, ["vm", "start", "ci-mac"])
        XCTAssertEqual(startedRole.exit, 0, startedRole.stdoutText)

        let holding = try await run(harness, ["status"])
        XCTAssertEqual(holding.result["keepAwakeHold"] as? Bool, true)
        XCTAssertTrue(Self.macHoldsKeepAwakeAssertion(), "a running slots role VM holds the Mac awake")

        let stoppedRole = try await run(harness, ["vm", "stop", "ci-mac"])
        XCTAssertEqual(stoppedRole.exit, 0, stoppedRole.stdoutText)
        let released = try await run(harness, ["status"])
        XCTAssertEqual(released.result["keepAwakeHold"] as? Bool, false)
        XCTAssertFalse(Self.macHoldsKeepAwakeAssertion())
        _ = rig
    }

    func testTurningKeepAwakeOffReleasesTheHoldWhileAPoolIsStillRunning() async throws {
        let (rig, harness) = try await started()
        let enabled = try await run(harness, ["settings", "set", "keepAwake", "true"])
        XCTAssertEqual(enabled.exit, 0, enabled.stdoutText)
        let startedPools = try await run(harness, ["pool", "start"])
        XCTAssertEqual(startedPools.exit, 0, startedPools.stdoutText)
        try await waitUntil { rig.world.pools.isAnyStarted }
        let holding = try await run(harness, ["status"])
        XCTAssertEqual(holding.result["keepAwakeHold"] as? Bool, true)

        let off = try await run(harness, ["settings", "set", "keepAwake", "false"])
        XCTAssertEqual(off.exit, 0, off.stdoutText)
        let status = try await run(harness, ["status"])
        XCTAssertEqual(status.result["keepAwakeHold"] as? Bool, false)
        XCTAssertTrue(rig.world.pools.isAnyStarted)
        XCTAssertFalse(Self.macHoldsKeepAwakeAssertion())

        let dryOn = try await run(harness, ["settings", "set", "keepAwake", "true", "--dry-run"])
        XCTAssertEqual(dryOn.exit, 0)
        let afterDry = try await run(harness, ["status"])
        XCTAssertEqual(afterDry.result["keepAwakeHold"] as? Bool, false)
        XCTAssertFalse(Self.macHoldsKeepAwakeAssertion(), "dry-run does not take the hold")
    }

    func testStoppingTheControlServerReleasesTheHold() async throws {
        let (rig, harness) = try await started()
        let enabled = try await run(harness, ["settings", "set", "keepAwake", "true"])
        XCTAssertEqual(enabled.exit, 0, enabled.stdoutText)
        let startedPools = try await run(harness, ["pool", "start"])
        XCTAssertEqual(startedPools.exit, 0, startedPools.stdoutText)
        try await waitUntil { rig.world.pools.isAnyStarted }
        XCTAssertTrue(Self.macHoldsKeepAwakeAssertion())

        rig.stopServer()
        XCTAssertFalse(Self.macHoldsKeepAwakeAssertion(), "the hold is released when Tartelet quits")
    }

    func testSchemaDescribesKeepAwakeSettingAndStatusField() async throws {
        let (_, harness) = try await started()
        let schema = try await run(harness, ["schema"])
        let commands = try XCTUnwrap(schema.result["commands"] as? [[String: Any]])
        let envelope = try XCTUnwrap(schema.result["envelope"] as? [String: Any])
        let byName = Dictionary(uniqueKeysWithValues: commands.compactMap { command -> (String, [String: Any])? in
            guard let name = (command["words"] as? [String])?.joined(separator: " ") else {
                return nil
            }
            return (name, command)
        })

        let statusSchema = try XCTUnwrap(byName["status"]?["resultSchema"] as? [String: Any])
        let statusProperties = try XCTUnwrap(statusSchema["properties"] as? [String: Any])
        XCTAssertNotNil(statusProperties["keepAwakeHold"], "status schema describes keepAwakeHold")
        XCTAssertTrue((statusSchema["required"] as? [String] ?? []).contains("keepAwakeHold"))

        let settingsDetails = (byName["settings get"]?["details"] as? String ?? "")
            + (byName["settings set"]?["details"] as? String ?? "")
            + (byName["status"]?["details"] as? String ?? "")
        XCTAssertTrue(settingsDetails.contains("keepAwake"), "schema documents the keepAwake setting")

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

        try await check(["settings", "get", "keepAwake"], command: "settings get")
        try await check(["settings", "set", "keepAwake", "true", "--dry-run"], command: "settings set")
        try await check(["settings", "set", "keepAwake", "maybe"], command: "settings set")
        try await check(["status"], command: "status")
        try await check(["settings", "set", "keepAwake", "true"], command: "settings set")
        try await check(["status"], command: "status")
    }

    private func waitUntil(_ condition: @escaping () -> Bool) async throws {
        for _ in 0 ..< 200 {
            if condition() {
                return
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("timed out waiting for the pool or role VM")
    }

    /// The host's idle-sleep assertions, as `pmset` reports them.
    private static func macHoldsKeepAwakeAssertion() -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        process.arguments = ["-g", "assertions"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        let output: Data
        do {
            try process.run()
            output = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
        } catch {
            XCTFail("pmset could not run: \(error)")
            return false
        }
        guard process.terminationStatus == 0 else {
            XCTFail("pmset exited with status \(process.terminationStatus)")
            return false
        }
        // Unrelated assertion names in pmset output can contain invalid UTF-8.
        return output.contains("PreventUserIdleSystemSleep".utf8) && output.contains("Tartelet keep-awake".utf8)
    }
}
