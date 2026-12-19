import ControlProtocol
import Foundation
import VirtualMachineDomain
import VirtualMachineTestSupport
import XCTest

/// `tartelet vm prune [--dry-run]` through the shipped helper, against fake Tart machines.
@MainActor
final class CLIBinaryHarnessPruneTests: XCTestCase {
    private var rig: SlotRig?
    private var harness: CLIBinaryHarness?

    override func tearDown() async throws {
        rig?.world.stopPools()
        rig?.stopServer()
        rig = nil
        harness = nil
        try await super.tearDown()
    }

    func testDryRunListsEachOrphanedRunnerCloneAndDeletesNothing() async throws {
        let (rig, harness) = try await started()
        seedOrphansAndKeepers(rig)

        let dry = try await run(harness, ["vm", "prune", "--dry-run"])
        XCTAssertEqual(dry.exit, 0, dry.stdoutText)
        XCTAssertEqual(dry.result["dryRun"] as? Bool, true)
        XCTAssertEqual((dry.result["deleted"] as? [[String: Any]] ?? []).count, 0)
        XCTAssertEqual((dry.result["failed"] as? [[String: Any]] ?? []).count, 0)

        let orphans = try orphansByName(dry)
        XCTAssertEqual(Set(orphans.keys), ["mac-template-1", "linux-template-2"])
        XCTAssertEqual(orphans["mac-template-1"]?["pool"] as? String, "macOS")
        XCTAssertEqual(orphans["linux-template-2"]?["pool"] as? String, "linux")
        XCTAssertEqual(
            orphans["mac-template-1"]?["reason"] as? String,
            "No running or starting runner owns this clone"
        )
        XCTAssertEqual(
            orphans["linux-template-2"]?["reason"] as? String,
            "No running or starting runner owns this clone"
        )
        assertKeepersRemain(rig)
        XCTAssertEqual(rig.world.host.libraries[rig.world.selectedLibrary]?["mac-template-1"], .stopped)
        XCTAssertEqual(rig.world.host.libraries[rig.world.selectedLibrary]?["linux-template-2"], .stopped)
        XCTAssertTrue(rig.world.host.deleted.isEmpty, "dry-run deletes nothing")
    }

    func testPruneDeletesExactlyTheClonesTheDryRunListed() async throws {
        let (rig, harness) = try await started()
        seedOrphansAndKeepers(rig)

        let dry = try await run(harness, ["vm", "prune", "--dry-run"])
        XCTAssertEqual(dry.exit, 0, dry.stdoutText)
        let listed = Set(try orphansByName(dry).keys)

        let pruned = try await run(harness, ["vm", "prune"])
        XCTAssertEqual(pruned.exit, 0, pruned.stdoutText)
        XCTAssertEqual(pruned.result["dryRun"] as? Bool, false)
        XCTAssertEqual((pruned.result["failed"] as? [[String: Any]] ?? []).count, 0)
        let deleted = Set((pruned.result["deleted"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String })
        XCTAssertEqual(deleted, listed)
        XCTAssertEqual(deleted, ["mac-template-1", "linux-template-2"])
        XCTAssertNil(rig.world.host.libraries[rig.world.selectedLibrary]?["mac-template-1"])
        XCTAssertNil(rig.world.host.libraries[rig.world.selectedLibrary]?["linux-template-2"])
        assertKeepersRemain(rig)
    }

    func testPruneNeverListsOrDeletesTemplatesManualVMsRolesLaunchersCopiesOrMachinesTarteletDidNotCreate() async throws {
        let (rig, harness) = try await started()
        seedOrphansAndKeepers(rig)
        try await rig.standardSetup()

        let dry = try await run(harness, ["vm", "prune", "--dry-run"])
        XCTAssertEqual(dry.exit, 0, dry.stdoutText)
        let names = Set(try orphansByName(dry).keys)
        for kept in [
            "mac-template", "linux-template", "ci-mac", "linux-1", "qa-1", "base", "desk", "stray-disk", "lab-2"
        ] {
            XCTAssertFalse(names.contains(kept), "\(kept) is not an orphaned runner clone")
        }

        let pruned = try await run(harness, ["vm", "prune"])
        XCTAssertEqual(pruned.exit, 0, pruned.stdoutText)
        assertKeepersRemain(rig)
        XCTAssertEqual(rig.world.host.libraries[SlotRig.lab]?["mac-template-1"], .stopped, "another library is left alone")
        XCTAssertEqual(rig.world.host.libraries[rig.world.selectedLibrary]?["qa-1"], .stopped, "a launcher Tart machine stays")
    }

    func testPruneNeverDeletesACloneOwnedByARunningOrStartingRunner() async throws {
        let (rig, harness) = try await started()
        seedKeepers(rig)
        rig.world.configurePoolsReady()
        let library = rig.world.selectedLibrary
        rig.world.host.libraries[library, default: [:]]["mac-template-1"] = .running
        rig.world.host.libraries[library, default: [:]]["linux-template-1"] = .running
        rig.world.host.libraries[library, default: [:]]["mac-template-2"] = .stopped
        rig.world.host.running.append(ManualMachineID(library: library, name: "mac-template-1"))
        rig.world.host.running.append(ManualMachineID(library: library, name: "linux-template-1"))

        let startedPools = try await run(harness, ["pool", "start"])
        XCTAssertEqual(startedPools.exit, 0, startedPools.stdoutText)
        try await waitUntil { rig.world.pools.fleet(.macOS).slotNamesInUse.contains("mac-template-1") }
        try await waitUntil { rig.world.pools.fleet(.linux).slotNamesInUse.contains("linux-template-1") }
        try await waitUntil { !rig.world.runners.running.isEmpty }

        let dry = try await run(harness, ["vm", "prune", "--dry-run"])
        XCTAssertEqual(dry.exit, 0, dry.stdoutText)
        let names = Set(try orphansByName(dry).keys)
        XCTAssertFalse(names.contains("mac-template-1"), "a running macOS runner keeps its clone")
        XCTAssertFalse(names.contains("linux-template-1"), "a running Linux runner keeps its clone")
        XCTAssertTrue(names.contains("mac-template-2"), "a leftover clone no slot owns is orphaned")

        let pruned = try await run(harness, ["vm", "prune"])
        XCTAssertEqual(pruned.exit, 0, pruned.stdoutText)
        XCTAssertEqual(rig.world.host.libraries[library]?["mac-template-1"], .running)
        XCTAssertEqual(rig.world.host.libraries[library]?["linux-template-1"], .running)
        XCTAssertNil(rig.world.host.libraries[library]?["mac-template-2"])
    }

    /// After the app restarts no fleet slot names the clone a runner job is still using, so Tart's own state decides.
    func testPruneNeverListsOrDeletesACloneTartReportsRunningEvenWhenNoSlotNamesIt() async throws {
        let (rig, harness) = try await started()
        seedOrphansAndKeepers(rig)
        let library = rig.world.selectedLibrary
        rig.world.host.libraries[library, default: [:]]["mac-template-3"] = .running
        rig.world.host.running.append(ManualMachineID(library: library, name: "mac-template-3"))
        XCTAssertTrue(rig.world.pools.fleet(.macOS).slotNamesInUse.isEmpty, "no slot of this app owns it")

        let dry = try await run(harness, ["vm", "prune", "--dry-run"])
        XCTAssertEqual(dry.exit, 0, dry.stdoutText)
        XCTAssertEqual(Set(try orphansByName(dry).keys), ["mac-template-1", "linux-template-2"])

        let pruned = try await run(harness, ["vm", "prune"])
        XCTAssertEqual(pruned.exit, 0, pruned.stdoutText)
        let deleted = Set((pruned.result["deleted"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String })
        XCTAssertEqual(deleted, ["mac-template-1", "linux-template-2"])
        XCTAssertEqual(rig.world.host.libraries[library]?["mac-template-3"], .running)
        XCTAssertFalse(rig.world.host.deleted.contains { $0.name == "mac-template-3" })
    }

    /// A `pool start` that claims a clone while prune waits for Tart's list must keep that clone.
    func testPruneKeepsACloneAPoolStartClaimsWhilePruneWaitsForTartsList() async throws {
        let (rig, harness) = try await started()
        seedOrphansAndKeepers(rig)
        rig.world.configurePoolsReady()
        let fleet = rig.world.pools.fleet(.macOS)
        var claimed = false
        let host = rig.world.host
        host.afterListing = { _ in
            // Prune deletes linux-template-2 first, so the next read is its re-check of mac-template-1.
            if !claimed, host.deleted.contains(where: { $0.name == "linux-template-2" }) {
                claimed = fleet.start(numberOfMachines: 1)
            }
        }

        let pruned = try await run(harness, ["vm", "prune"])
        XCTAssertTrue(claimed, "the pool started during prune's wait")
        XCTAssertTrue(fleet.slotNamesInUse.contains("mac-template-1"))
        XCTAssertEqual(pruned.exit, 0, pruned.stdoutText)
        let deleted = (pruned.result["deleted"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }
        XCTAssertEqual(deleted, ["linux-template-2"], "mac-template-1 was claimed before prune could delete it: \(pruned.stdoutText)")
        XCTAssertFalse(rig.world.host.deleted.contains { $0.name == "mac-template-1" })
    }

    func testPruneAgainWhenNothingIsOrphanedSucceedsAndReportsNoChanges() async throws {
        let (rig, harness) = try await started()
        seedOrphansAndKeepers(rig)

        let first = try await run(harness, ["vm", "prune"])
        XCTAssertEqual(first.exit, 0, first.stdoutText)

        let again = try await run(harness, ["vm", "prune"])
        XCTAssertEqual(again.exit, 0, again.stdoutText)
        XCTAssertEqual(again.json["ok"] as? Bool, true)
        XCTAssertEqual((again.result["orphans"] as? [[String: Any]] ?? []).count, 0)
        XCTAssertEqual((again.result["deleted"] as? [[String: Any]] ?? []).count, 0)
        XCTAssertEqual((again.result["failed"] as? [[String: Any]] ?? []).count, 0)
        assertKeepersRemain(rig)
    }

    func testAProtectedCloneIsNeverListedOrPruned() async throws {
        let (rig, harness) = try await started()
        seedOrphansAndKeepers(rig)
        try rig.world.manualMachines.setProtected("mac-template-1", true)

        let dry = try await run(harness, ["vm", "prune", "--dry-run"])
        XCTAssertEqual(dry.exit, 0, dry.stdoutText)
        XCTAssertFalse(Set(try orphansByName(dry).keys).contains("mac-template-1"))

        let pruned = try await run(harness, ["vm", "prune"])
        XCTAssertEqual(pruned.exit, 0, pruned.stdoutText)
        XCTAssertEqual(rig.world.host.libraries[rig.world.selectedLibrary]?["mac-template-1"], .stopped)
        XCTAssertNil(rig.world.host.libraries[rig.world.selectedLibrary]?["linux-template-2"])
    }

    func testADeleteFailureReturnsAStructuredErrorNamingTheClone() async throws {
        let (rig, harness) = try await started()
        seedOrphansAndKeepers(rig)
        rig.world.host.deleteFailures["mac-template-1"] = "Tart refused to delete mac-template-1"

        let pruned = try await run(harness, ["vm", "prune"])
        XCTAssertEqual(pruned.exit, 1, pruned.stdoutText)
        XCTAssertEqual(pruned.code, "deleteFailed")
        XCTAssertTrue(
            (pruned.error?["message"] as? String ?? "").contains("mac-template-1"),
            pruned.stdoutText
        )
        let reasons = pruned.error?["reasons"] as? [String] ?? []
        XCTAssertTrue(
            reasons.contains { $0.contains("linux-template-2") },
            "the error reports the clone that was deleted: \(pruned.stdoutText)"
        )
        XCTAssertEqual(rig.world.host.libraries[rig.world.selectedLibrary]?["mac-template-1"], .stopped)
        XCTAssertNil(
            rig.world.host.libraries[rig.world.selectedLibrary]?["linux-template-2"],
            "a clone Tart could delete is still removed"
        )
        assertKeepersRemain(rig)
    }

    func testPruneRepliesMatchTheSchemaAndAClosedAppExits69() async throws {
        let (rig, harness) = try await started()
        seedOrphansAndKeepers(rig)

        let schemaReply = try await run(harness, ["schema"])
        let commands = try XCTUnwrap(schemaReply.result["commands"] as? [[String: Any]])
        let envelope = try XCTUnwrap(schemaReply.result["envelope"] as? [String: Any])
        let command = try XCTUnwrap(commands.first { ($0["words"] as? [String]) == ["vm", "prune"] })
        let flags = (command["flags"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }
        XCTAssertTrue(flags.contains("--dry-run"))
        XCTAssertEqual(command["writes"] as? Bool, true)
        let resultSchema = try XCTUnwrap(command["resultSchema"] as? [String: Any])
        let errorSchema = try XCTUnwrap(command["errorSchema"] as? [String: Any])
        XCTAssertFalse((resultSchema["description"] as? String ?? "").contains("No result schema is documented"))

        let dry = try await run(harness, ["vm", "prune", "--dry-run"])
        ControlJSONSchemaCheck.assertValid(dry.json, schema: envelope)
        ControlJSONSchemaCheck.assertValid(try XCTUnwrap(dry.json["result"]), schema: resultSchema)

        let usage = try await run(harness, ["vm", "prune", "--nope"])
        XCTAssertEqual(usage.exit, 2)
        ControlJSONSchemaCheck.assertValid(usage.json, schema: envelope)
        ControlJSONSchemaCheck.assertValid(try XCTUnwrap(usage.json["error"]), schema: errorSchema)

        rig.world.host.deleteFailures["mac-template-1"] = "Tart refused to delete mac-template-1"
        let failed = try await run(harness, ["vm", "prune"])
        XCTAssertEqual(failed.exit, 1)
        ControlJSONSchemaCheck.assertValid(failed.json, schema: envelope)
        ControlJSONSchemaCheck.assertValid(try XCTUnwrap(failed.json["error"]), schema: errorSchema)

        rig.stopServer()
        let missing = try await harness.run(["vm", "prune"])
        CLIEnvelope.assertValid(missing)
        XCTAssertEqual(missing.exit, 69)
        XCTAssertEqual(missing.code, "not-running")
        XCTAssertEqual(missing.exit, missing.envelopeExit)
    }

    private func started() async throws -> (SlotRig, CLIBinaryHarness) {
        let binary = try CLIBinaryHarness.requireBinary()
        let rig = try await SlotRig()
        rig.world.settings[pool: .macOS, \.virtualMachine] = .virtualMachine("mac-template")
        rig.world.settings[pool: .linux, \.virtualMachine] = .virtualMachine("linux-template")
        seedKeepers(rig)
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

    private func seedKeepers(_ rig: SlotRig) {
        let library = rig.world.selectedLibrary
        rig.world.host.libraries[library, default: [:]]["mac-template"] = .stopped
        rig.world.host.libraries[library, default: [:]]["linux-template"] = .stopped
        rig.world.host.libraries[library, default: [:]]["desk"] = .stopped
        rig.world.host.libraries[library, default: [:]]["stray-disk"] = .stopped
        rig.world.host.libraries[library, default: [:]]["qa-1"] = .stopped
        rig.world.host.libraries[SlotRig.lab, default: [:]]["mac-template-1"] = .stopped
    }

    private func seedOrphansAndKeepers(_ rig: SlotRig) {
        seedKeepers(rig)
        let library = rig.world.selectedLibrary
        rig.world.host.libraries[library, default: [:]]["mac-template-1"] = .stopped
        rig.world.host.libraries[library, default: [:]]["linux-template-2"] = .stopped
    }

    private func assertKeepersRemain(_ rig: SlotRig, file: StaticString = #filePath, line: UInt = #line) {
        let library = rig.world.selectedLibrary
        let machines = rig.world.host.libraries[library] ?? [:]
        XCTAssertEqual(machines["mac-template"], .stopped, file: file, line: line)
        XCTAssertEqual(machines["linux-template"], .stopped, file: file, line: line)
        XCTAssertEqual(machines["ci-mac"], .stopped, file: file, line: line)
        XCTAssertEqual(machines["linux-1"], .stopped, file: file, line: line)
        XCTAssertEqual(machines["base"], .stopped, file: file, line: line)
        XCTAssertEqual(machines["desk"], .stopped, file: file, line: line)
        XCTAssertEqual(machines["stray-disk"], .stopped, file: file, line: line)
        XCTAssertEqual(machines["qa-1"], .stopped, file: file, line: line)
        XCTAssertEqual(rig.world.host.libraries[SlotRig.lab]?["lab-2"], .running, file: file, line: line)
        XCTAssertEqual(rig.world.host.libraries[SlotRig.lab]?["mac-template-1"], .stopped, file: file, line: line)
        XCTAssertTrue(rig.world.manualMachines.machines.contains { $0.id.name == "ci-mac" }, file: file, line: line)
        XCTAssertNotNil(rig.world.manualMachines.launcherNamed("qa-1"), file: file, line: line)
    }

    private func orphansByName(_ reply: CLIBinaryHarness.Reply) throws -> [String: [String: Any]] {
        let rows = try XCTUnwrap(reply.result["orphans"] as? [[String: Any]], reply.stdoutText)
        var byName: [String: [String: Any]] = [:]
        for row in rows {
            let name = try XCTUnwrap(row["name"] as? String)
            byName[name] = row
        }
        return byName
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
