import ControlProtocol
import Foundation
import VirtualMachineDomain
import XCTest

/// `pool start|stop|drain`, through the real command and the real server on a temporary socket, with a stub runner backend.
@MainActor
final class PoolCommandScenarioTests: XCTestCase {
    private var rig: SlotRig?

    override func tearDown() async throws {
        rig?.world.stopPools()
        rig?.stopServer()
        rig = nil
        try await super.tearDown()
    }

    private func started() async throws -> SlotRig {
        let rig = try await SlotRig()
        rig.startServer()
        self.rig = rig
        return rig
    }

    func testTemplateSetChecksTheGuestOSBeforeSavingAnySetting() async throws {
        let rig = try await started()
        let world = rig.world
        world.host.libraries[world.selectedLibrary] = ["mac-base": .stopped, "linux-base": .stopped]
        world.host.specs["mac-base"] = GuestSpec(os: .linux, cpuCount: 2, memoryBytes: 4 * gib)
        world.host.specs["linux-base"] = GuestSpec(os: .macOS, cpuCount: 3, memoryBytes: 4 * gib)

        let refused = try await rig.run("settings", "set", "cpuOvercommit", "2", "macOS.template", "mac-base")
        XCTAssertEqual(refused.exit, 1)
        XCTAssertEqual(refused.code, "refused")
        XCTAssertTrue(refused.message.contains("Linux"))
        XCTAssertTrue(refused.message.contains("macOS.template"))
        XCTAssertTrue(refused.message.contains("tartelet images list"))
        XCTAssertEqual(world.settings.cpuOvercommit, 1)

        let dry = try await rig.run("settings", "set", "linux.template", "linux-base", "--dry-run")
        XCTAssertEqual(dry.code, "refused")
        let saved = try await rig.run("settings", "set", "linux.template", "mac-base", "macOS.template", "linux-base")
        XCTAssertEqual(saved.exit, 0, saved.message)
        let cleared = try await rig.run("settings", "set", "macOS.template", "unknown")
        XCTAssertEqual(cleared.exit, 0, cleared.message)
    }

    func testTemplateSetReadsTheProposedLibraryEvenWhenItFollowsTheName() async throws {
        let rig = try await started()
        let folder = FileManager.default.temporaryDirectory.path(percentEncoded: false)
        rig.world.host.unreadableSpecs = [ManualMachineID(library: folder, name: "base")]
        let refused = try await rig.run("settings", "set", "macOS.template", "base", "tartHome", folder)
        XCTAssertEqual(refused.code, "refused")
        XCTAssertTrue(refused.message.contains("could not read the OS"))
        XCTAssertNil(rig.world.settings.tartHomeFolderURL)

        let saved = try await rig.run("settings", "set", "macOS.template", "base")
        XCTAssertEqual(saved.exit, 0, saved.message)
    }

    func testStartStopAndDrainChangeThePoolAndStatusReportsIt() async throws {
        let rig = try await started()
        rig.world.configurePoolsReady()

        let started = try await rig.run("pool", "start")
        XCTAssertEqual(started.exit, 0, started.json.description)
        XCTAssertEqual(started.result["action"] as? String, "start")
        XCTAssertEqual(started.result["state"] as? String, "started")
        try await waitUntil { rig.world.pools.fleet(.macOS).isStarted && rig.world.pools.fleet(.linux).isStarted }

        let afterStart = try await rig.run("status")
        XCTAssertEqual(pool(afterStart, "macOS")?["started"] as? Bool, true)
        XCTAssertEqual(pool(afterStart, "linux")?["started"] as? Bool, true)

        let again = try await rig.run("pool", "start")
        XCTAssertEqual(again.exit, 0, "starting an already started pool is a no-op")
        XCTAssertEqual(again.result["state"] as? String, "started")

        try await waitUntil { !rig.world.runners.running.isEmpty }
        let drained = try await rig.run("pool", "drain")
        XCTAssertEqual(drained.exit, 0, drained.json.description)
        XCTAssertEqual(drained.result["action"] as? String, "drain")
        XCTAssertEqual(drained.result["state"] as? String, "draining")
        XCTAssertTrue(rig.world.pools.fleet(.macOS).isStopping)
        XCTAssertFalse(rig.world.runners.running.isEmpty, "drain lets a running job finish")

        let afterDrain = try await rig.run("status")
        XCTAssertEqual(pool(afterDrain, "macOS")?["stopping"] as? Bool, true)

        let drainAgain = try await rig.run("pool", "drain")
        XCTAssertEqual(drainAgain.exit, 0)
        XCTAssertEqual(drainAgain.result["state"] as? String, "draining")

        rig.world.runners.finishAll()
        try await waitUntil { !rig.world.pools.fleet(.macOS).isStarted && !rig.world.pools.fleet(.linux).isStarted }

        let stoppedStatus = try await rig.run("status")
        XCTAssertEqual(pool(stoppedStatus, "macOS")?["started"] as? Bool, false)

        let startedAgain = try await rig.run("pool", "start")
        XCTAssertEqual(startedAgain.exit, 0)
        try await waitUntil { !rig.world.runners.running.isEmpty }

        let stopped = try await rig.run("pool", "stop")
        XCTAssertEqual(stopped.exit, 0, stopped.json.description)
        XCTAssertEqual(stopped.result["action"] as? String, "stop")
        XCTAssertEqual(stopped.result["state"] as? String, "stopped")
        try await waitUntil { !rig.world.pools.isAnyStarted }

        let stopAgain = try await rig.run("pool", "stop")
        XCTAssertEqual(stopAgain.exit, 0, "stopping an already stopped pool is a no-op")
        XCTAssertEqual(stopAgain.result["state"] as? String, "stopped")

        let afterStop = try await rig.run("status")
        XCTAssertEqual(pool(afterStop, "macOS")?["started"] as? Bool, false)
        XCTAssertEqual(pool(afterStop, "linux")?["started"] as? Bool, false)
    }

    func testStartRefusesMissingSettingsAndCapacityAndChangesNothing() async throws {
        let rig = try await started()

        let missing = try await rig.run("pool", "start")
        XCTAssertEqual(missing.exit, 1)
        XCTAssertEqual(missing.code, "notReady")
        XCTAssertFalse(missing.reasons.isEmpty, "\(missing.json)")
        XCTAssertFalse(rig.world.pools.isAnyStarted)

        rig.world.configurePoolsReady()
        rig.world.capacityHost.memoryPressure = .critical
        let capacity = try await rig.run("pool", "start")
        XCTAssertEqual(capacity.exit, 1)
        XCTAssertEqual(capacity.code, "capacity")
        XCTAssertFalse(capacity.reasons.isEmpty, "\(capacity.json)")
        XCTAssertFalse(rig.world.pools.isAnyStarted)
        XCTAssertTrue(rig.world.runners.events.isEmpty, "a refused start clones nothing")

        let status = try await rig.run("status")
        XCTAssertEqual(pool(status, "macOS")?["started"] as? Bool, false)
    }

    func testWaitEndsPendingWhenDrainHasNotFinishedAndSucceedsWhenThePoolStops() async throws {
        let rig = try await started()
        rig.world.configurePoolsReady()
        let started = try await rig.run("pool", "start")
        XCTAssertEqual(started.exit, 0)
        try await waitUntil { !rig.world.runners.running.isEmpty }

        let pending = try await rig.run("pool", "drain", "--wait", "1")
        XCTAssertEqual(pending.exit, 3)
        XCTAssertEqual(pending.code, "stillPending")
        XCTAssertTrue(rig.world.pools.fleet(.macOS).isStopping)

        rig.world.runners.finishAll()
        let waited = try await rig.run("pool", "drain", "--wait", "5")
        XCTAssertEqual(waited.exit, 0, waited.json.description)
        XCTAssertEqual(waited.result["state"] as? String, "stopped")

        let startWait = try await rig.run("pool", "start", "--wait", "5")
        XCTAssertEqual(startWait.exit, 0, startWait.json.description)
        XCTAssertEqual(startWait.result["state"] as? String, "started")

        try await waitUntil { !rig.world.runners.running.isEmpty }
        let stopWait = try await rig.run("pool", "stop", "--wait", "5")
        XCTAssertEqual(stopWait.exit, 0, stopWait.json.description)
        XCTAssertEqual(stopWait.result["state"] as? String, "stopped")
    }

    func testUnknownFlagsAndBadWaitValuesExitTwoAndAClosedAppExits69() async throws {
        let rig = try await started()
        rig.world.configurePoolsReady()

        let unknown = try await rig.run("pool", "start", "--verbose")
        XCTAssertEqual(unknown.exit, 2)
        XCTAssertEqual(unknown.code, "usage")

        let badWait = try await rig.run("pool", "stop", "--wait", "soon")
        XCTAssertEqual(badWait.exit, 2)
        XCTAssertEqual(badWait.code, "usage")

        let missingWait = try await rig.run("pool", "drain", "--wait")
        XCTAssertEqual(missingWait.exit, 2)

        rig.stopServer()
        let closed = try await rig.run("pool", "start")
        XCTAssertEqual(closed.exit, 69)
        XCTAssertEqual(closed.code, "not-running")
    }

    func testSchemaListsThePoolCommandsTheirFlagsAndTheirContracts() async throws {
        let rig = try await started()
        let schema = try await rig.run("schema")
        let commands = try XCTUnwrap(schema.result["commands"] as? [[String: Any]])
        let names = Set(commands.compactMap { ($0["words"] as? [String])?.joined(separator: " ") })
        XCTAssertTrue(names.isSuperset(of: ["pool start", "pool stop", "pool drain"]))
        for name in ["pool start", "pool stop", "pool drain"] {
            let command = try XCTUnwrap(commands.first { ($0["words"] as? [String])?.joined(separator: " ") == name })
            let flags = (command["flags"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }
            XCTAssertEqual(flags, ["--wait"], name)
            XCTAssertEqual(command["writes"] as? Bool, true, name)
            XCTAssertNotNil(command["resultSchema"] as? [String: Any], name)
            XCTAssertNotNil(command["errorSchema"] as? [String: Any], name)
            XCTAssertFalse((command["errors"] as? [[String: Any]] ?? []).isEmpty, name)
        }
    }

    private func pool(_ reply: SlotRig.Reply, _ name: String) -> [String: Any]? {
        (reply.result["pools"] as? [String: [String: Any]])?[name]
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
