import ControlProtocol
import Foundation
import VirtualMachineDomain
import XCTest

/// The shipped `tartelet` binary driving `pool start|stop|drain` against a stub runner backend.
@MainActor
final class CLIBinaryHarnessPoolTests: XCTestCase {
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

    func testPoolStartStopAndDrainThroughTheCLIBinary() async throws {
        let (rig, harness) = try await started()

        let started = try await run(harness, ["pool", "start"])
        XCTAssertEqual(started.exit, 0, started.stdoutText)
        XCTAssertEqual(started.result["state"] as? String, "started")
        try await waitUntil { rig.world.pools.isAnyStarted }

        let status = try await run(harness, ["status"])
        XCTAssertEqual(((status.result["pools"] as? [String: [String: Any]])?["macOS"])?["started"] as? Bool, true)

        let again = try await run(harness, ["pool", "start"])
        XCTAssertEqual(again.exit, 0)
        XCTAssertEqual(again.result["state"] as? String, "started")

        try await waitUntil { !rig.world.runners.running.isEmpty }
        let drained = try await run(harness, ["pool", "drain"])
        XCTAssertEqual(drained.exit, 0, drained.stdoutText)
        XCTAssertEqual(drained.result["state"] as? String, "draining")

        let drainingStatus = try await run(harness, ["status"])
        XCTAssertEqual(((drainingStatus.result["pools"] as? [String: [String: Any]])?["macOS"])?["stopping"] as? Bool, true)

        rig.world.runners.finishAll()
        try await waitUntil { !rig.world.pools.isAnyStarted }

        let startAgain = try await run(harness, ["pool", "start"])
        XCTAssertEqual(startAgain.exit, 0)
        try await waitUntil { !rig.world.runners.running.isEmpty }

        let stopped = try await run(harness, ["pool", "stop"])
        XCTAssertEqual(stopped.exit, 0, stopped.stdoutText)
        XCTAssertEqual(stopped.result["state"] as? String, "stopped")

        let stopAgain = try await run(harness, ["pool", "stop"])
        XCTAssertEqual(stopAgain.exit, 0)
        XCTAssertEqual(stopAgain.result["state"] as? String, "stopped")

        let after = try await run(harness, ["status"])
        XCTAssertEqual(((after.result["pools"] as? [String: [String: Any]])?["macOS"])?["started"] as? Bool, false)
    }

    func testPoolWaitPendingUsageAndClosedAppThroughTheCLIBinary() async throws {
        let (rig, harness) = try await started()

        let started = try await run(harness, ["pool", "start", "--wait", "5"])
        XCTAssertEqual(started.exit, 0, started.stdoutText)
        try await waitUntil { !rig.world.runners.running.isEmpty }

        let pending = try await run(harness, ["pool", "drain", "--wait", "1"])
        XCTAssertEqual(pending.exit, 3, pending.stdoutText)
        XCTAssertEqual(pending.code, "stillPending")

        let unknown = try await run(harness, ["pool", "start", "--verbose"])
        XCTAssertEqual(unknown.exit, 2)
        XCTAssertEqual(unknown.code, "usage")

        let badWait = try await run(harness, ["pool", "stop", "--wait", "soon"])
        XCTAssertEqual(badWait.exit, 2)

        rig.stopServer()
        let closed = try await harness.run(["pool", "start"])
        CLIEnvelope.assertValid(closed)
        XCTAssertEqual(closed.exit, 69)
        XCTAssertEqual(closed.code, "not-running")
    }

    func testPoolRefusalsAndSchemaContractsThroughTheCLIBinary() async throws {
        let binary = try CLIBinaryHarness.requireBinary()
        let rig = try await SlotRig()
        rig.startServer()
        self.rig = rig
        let harness = CLIBinaryHarness(binary: binary, socketPath: rig.socket)
        self.harness = harness

        let refused = try await run(harness, ["pool", "start"])
        XCTAssertEqual(refused.exit, 1, refused.stdoutText)
        XCTAssertEqual(refused.code, "notReady")
        XCTAssertFalse((refused.error?["reasons"] as? [String] ?? []).isEmpty)
        XCTAssertFalse(rig.world.pools.isAnyStarted)

        let waitedRefusal = try await run(harness, ["pool", "start", "--wait", "0"])
        XCTAssertEqual(waitedRefusal.exit, 1, waitedRefusal.stdoutText)
        XCTAssertEqual(waitedRefusal.code, "notReady")
        XCTAssertFalse(rig.world.pools.isAnyStarted)

        rig.world.configurePoolsReady()
        rig.world.capacityHost.memoryPressure = .critical
        let capacity = try await run(harness, ["pool", "start"])
        XCTAssertEqual(capacity.exit, 1, capacity.stdoutText)
        XCTAssertEqual(capacity.code, "capacity")
        XCTAssertFalse(rig.world.pools.isAnyStarted)

        let schema = try await run(harness, ["schema"])
        let commands = try XCTUnwrap(schema.result["commands"] as? [[String: Any]])
        let envelope = try XCTUnwrap(schema.result["envelope"] as? [String: Any])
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
            if reply.ok {
                let resultSchema = try XCTUnwrap(command["resultSchema"] as? [String: Any], name)
                let result = try XCTUnwrap(reply.json["result"], "\(name) success has result")
                ControlJSONSchemaCheck.assertValid(result, schema: resultSchema)
            } else {
                let errorSchema = try XCTUnwrap(command["errorSchema"] as? [String: Any], name)
                let error = try XCTUnwrap(reply.json["error"], "\(name) error has error")
                ControlJSONSchemaCheck.assertValid(error, schema: errorSchema)
            }
        }

        try await check(["pool", "start"], command: "pool start")
        try await check(["pool", "start", "--verbose"], command: "pool start")
        rig.world.capacityHost.memoryPressure = .normal
        try await check(["pool", "start"], command: "pool start")
        try await check(["pool", "drain"], command: "pool drain")
        try await check(["pool", "drain", "--wait", "soon"], command: "pool drain")
        rig.world.runners.finishAll()
        try await waitUntil { !rig.world.pools.isAnyStarted }
        try await check(["pool", "stop"], command: "pool stop")
        try await check(["pool", "stop", "--nope"], command: "pool stop")
    }

    private func waitUntil(_ condition: @escaping () -> Bool) async throws {
        for _ in 0 ..< 200 {
            if condition() {
                return
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("timed out waiting for the pool")
    }
}
