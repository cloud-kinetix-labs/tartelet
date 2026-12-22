import ControlData
import ControlProtocol
import Foundation
import VirtualMachineDomain
import XCTest

/// `tartelet images list` through the shipped helper.
@MainActor
final class CLIBinaryHarnessImagesTests: XCTestCase {
    private var rig: SlotRig?
    private var harness: CLIBinaryHarness?

    override func tearDown() async throws {
        rig?.stopServer()
        rig = nil
        harness = nil
        try await super.tearDown()
    }

    func testImagesListSeparatesOfflineReferencesFromUnreadableGuests() async throws {
        let (rig, harness) = try await started()
        try await prepareWorld(rig)
        try await seedInventory(rig)
        let host = rig.world.host
        host.libraries[SlotRig.lab] = nil
        host.running.removeAll { $0.library == SlotRig.lab }
        host.unreadableSpecs.insert(ManualMachineID(library: rig.world.selectedLibrary, name: "linux-template"))

        let reply = try await run(harness, ["images", "list", "--json"])
        XCTAssertEqual(reply.exit, 0, reply.stdoutText)
        try await assertMatchesResultSchema(harness, reply)
        for field in ["machines", "places"] {
            let rows = try XCTUnwrap(reply.result[field] as? [[String: Any]])
            XCTAssertFalse(rows.contains { $0["name"] as? String == "lab-2" })
            let unreadable = rows.filter { $0["system"] as? String == "unreadable" }
            XCTAssertEqual(unreadable.compactMap { $0["name"] as? String }, ["linux-template"])
            XCTAssertNil(unreadable.first?["cpus"])
            XCTAssertNil(unreadable.first?["memoryBytes"])
            XCTAssertTrue(rows.contains { $0["name"] as? String == "mac-template" && $0["system"] as? String == "darwin" })
        }
        let stale = try XCTUnwrap(reply.result["staleReferences"] as? [[String: String]])
        XCTAssertEqual(stale, [["name": "lab-2", "library": SlotRig.lab, "fix": "tartelet vm remove lab-2"]])

        let table = try await harness.run(["images", "list", "--text"])
        XCTAssertEqual(table.exit, 0)
        let lines = table.stdoutText.split(separator: "\n")
        XCTAssertTrue(lines.contains { $0.contains("linux-template") && $0.contains("unreadable") })
        XCTAssertTrue(lines.contains { $0.contains("mac-template") && $0.contains("darwin") })
        XCTAssertTrue(lines.contains { $0.contains(SlotRig.lab) && $0.contains("tartelet vm remove lab-2") })
    }

    func testImagesListMarksUnreadableGuestAndKeepsItsNeighbors() async throws {
        let (rig, harness) = try await started()
        try await prepareWorld(rig)
        try await seedInventory(rig)
        let library = rig.world.selectedLibrary
        rig.world.host.unreadableSpecs.insert(ManualMachineID(library: library, name: "linux-template"))

        let reply = try await run(harness, ["images", "list"])
        XCTAssertEqual(reply.exit, 0)
        let machines = try machinesByName(reply)
        XCTAssertEqual(machines["mac-template"]?["system"] as? String, "darwin")
        let unreadable = try XCTUnwrap(machines["linux-template"])
        XCTAssertEqual(unreadable["system"] as? String, "unreadable")
        XCTAssertEqual(unreadable["use"] as? String, "poolTemplate")
        XCTAssertEqual(unreadable["state"] as? String, "stopped")
        XCTAssertNil(unreadable["cpus"])
        XCTAssertNil(unreadable["memoryBytes"])
        try await assertMatchesResultSchema(harness, reply)

        let table = try await harness.run(["images", "list", "--text"])
        XCTAssertEqual(table.exit, 0)
        XCTAssertTrue(table.stdoutText.contains("unreadable"))
        let check = try await run(harness, ["layout", "check"])
        XCTAssertEqual(check.exit, 1)
    }

    func testImagesListReturnsEachLocalMachineAndDoesNotSaveTheManualList() async throws {
        let (rig, harness) = try await started()
        try await prepareWorld(rig)
        try await seedInventory(rig)
        try await rig.standardSetup()

        let saves = rig.world.manualStore.saves
        let reply = try await run(harness, ["images", "list"])
        XCTAssertEqual(reply.exit, 0, reply.stdoutText)
        XCTAssertEqual(reply.json["ok"] as? Bool, true)
        XCTAssertEqual(rig.world.manualStore.saves, saves, "images list does not add machines to the manual VM list")
        try await assertMatchesResultSchema(harness, reply)

        XCTAssertEqual(reply.result["selectedLibrary"] as? String, rig.world.selectedLibrary)
        let byName = try machinesByName(reply)

        let macTemplate = try XCTUnwrap(byName["mac-template"])
        XCTAssertEqual(macTemplate["library"] as? String, rig.world.selectedLibrary)
        XCTAssertEqual(macTemplate["system"] as? String, "darwin")
        XCTAssertEqual(macTemplate["cpus"] as? Int, 3)
        XCTAssertEqual(macTemplate["memoryBytes"] as? Int, 4 << 30)
        XCTAssertEqual(macTemplate["state"] as? String, "stopped")
        XCTAssertEqual(macTemplate["use"] as? String, "poolTemplate")

        let linuxTemplate = try XCTUnwrap(byName["linux-template"])
        XCTAssertEqual(linuxTemplate["system"] as? String, "linux")
        XCTAssertEqual(linuxTemplate["cpus"] as? Int, 2)
        XCTAssertEqual(linuxTemplate["use"] as? String, "poolTemplate")

        let clone = try XCTUnwrap(byName["mac-template-1"])
        XCTAssertEqual(clone["state"] as? String, "running")
        XCTAssertEqual(clone["use"] as? String, "runnerClone")

        let role = try XCTUnwrap(byName["ci-mac"])
        XCTAssertEqual(role["use"] as? String, "slotsRole")
        XCTAssertEqual(role["library"] as? String, rig.world.selectedLibrary)

        let manual = try XCTUnwrap(byName["linux-1"])
        XCTAssertEqual(manual["use"] as? String, "manualVM")
        XCTAssertEqual(manual["system"] as? String, "linux")

        let unused = try XCTUnwrap(byName["base"])
        XCTAssertEqual(unused["use"] as? String, "unused")

        let launcherRole = try XCTUnwrap(byName["qa-1"])
        XCTAssertNil(launcherRole["library"], "a launcher VM has no Tart library")
        XCTAssertEqual(launcherRole["use"] as? String, "slotsRole")
        XCTAssertEqual(launcherRole["system"] as? String, "other")

        let lab = try XCTUnwrap(byName["lab-2"], "a library Tartelet already knows is listed")
        XCTAssertEqual(lab["library"] as? String, SlotRig.lab)
        XCTAssertEqual(lab["state"] as? String, "running")
        XCTAssertEqual(lab["use"] as? String, "manualVM")

        XCTAssertEqual(rig.world.manualStore.saves, saves, "images list still leaves the saved manual list unchanged")
    }

    func testImagesListSeesALibraryOnlyAfterTarteletAlreadyKnowsIt() async throws {
        let (rig, harness) = try await started()
        try await prepareWorld(rig)
        let library = rig.world.selectedLibrary
        rig.world.host.libraries[library, default: [:]]["mac-template"] = .stopped
        rig.world.host.specs["mac-template"] = GuestSpec(os: .macOS, cpuCount: 3, memoryBytes: 4 << 30)

        let before = try await run(harness, ["images", "list"])
        XCTAssertEqual(before.exit, 0, before.stdoutText)
        let namesBefore = Set((before.result["machines"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String })
        XCTAssertTrue(namesBefore.contains("mac-template"))
        XCTAssertFalse(namesBefore.contains("lab-2"), "an unknown library is not scanned and is not added")
        XCTAssertEqual(rig.world.manualStore.saved.references.filter { $0.id.name == "lab-2" }.count, 0)

        let listed = try await run(harness, ["vm", "list"])
        XCTAssertEqual(listed.exit, 0)
        let after = try await run(harness, ["images", "list"])
        XCTAssertEqual(after.exit, 0, after.stdoutText)
        let namesAfter = Set((after.result["machines"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String })
        XCTAssertTrue(namesAfter.contains("lab-2"), "once vm list has saved the other library, images list reads it")
    }

    func testImagesListReportsALauncherClaimedTartMachineOnceAsTheLauncherRow() async throws {
        let (rig, harness) = try await started()
        try await prepareWorld(rig)
        try await seedInventory(rig)
        rig.world.host.libraries[rig.world.selectedLibrary, default: [:]]["qa-1"] = .running
        rig.world.host.running.append(ManualMachineID(library: rig.world.selectedLibrary, name: "qa-1"))
        rig.qa.status = "running (pid 1)"

        let reply = try await run(harness, ["images", "list"])
        XCTAssertEqual(reply.exit, 0, reply.stdoutText)
        let machines = try XCTUnwrap(reply.result["machines"] as? [[String: Any]])
        let qa = machines.filter { $0["name"] as? String == "qa-1" }
        XCTAssertEqual(qa.count, 1, "the Tart machine a launcher VM runs is that launcher's row")
        XCTAssertNil(qa.first?["library"], "a launcher VM has no Tart library")
        XCTAssertEqual(qa.first?["use"] as? String, "manualVM")
        XCTAssertEqual(qa.first?["state"] as? String, "running")
        XCTAssertEqual(rig.world.manualStore.saved.references.filter { $0.id.name == "qa-1" }.count, 0)

        rig.world.host.unreadableSpecs.insert(ManualMachineID(library: rig.world.selectedLibrary, name: "qa-1"))
        let partial = try await run(harness, ["images", "list"])
        let rows = try machinesByName(partial)
        XCTAssertEqual(rows["qa-1"]?["system"] as? String, "unreadable")
        XCTAssertNil(rows["qa-1"]?["cpus"])
    }

    func testImagesListMissingTartOrUnreadableLibraryReturnsAStructuredError() async throws {
        let (rig, harness) = try await started()
        try await prepareWorld(rig)
        try await seedInventory(rig)

        let schema = try await run(harness, ["schema"])
        let commands = try XCTUnwrap(schema.result["commands"] as? [[String: Any]])
        let command = try XCTUnwrap(commands.first { ($0["words"] as? [String]) == ["images", "list"] })
        let errorSchema = try XCTUnwrap(command["errorSchema"] as? [String: Any])

        rig.world.host.tartMissing = true
        let missing = try await run(harness, ["images", "list"])
        XCTAssertEqual(missing.exit, 1)
        XCTAssertEqual(missing.code, "tartMissing")
        XCTAssertEqual(missing.json["ok"] as? Bool, false)
        XCTAssertFalse((missing.error?["message"] as? String ?? "").isEmpty)
        ControlJSONSchemaCheck.assertValid(try XCTUnwrap(missing.json["error"]), schema: errorSchema)
        rig.world.host.tartMissing = false

        rig.world.host.libraries[rig.world.selectedLibrary] = nil
        let unreadable = try await run(harness, ["images", "list"])
        XCTAssertEqual(unreadable.exit, 1)
        XCTAssertEqual(unreadable.code, "libraryUnavailable")
        XCTAssertEqual(unreadable.json["ok"] as? Bool, false)
        XCTAssertFalse((unreadable.error?["message"] as? String ?? "").isEmpty)
        ControlJSONSchemaCheck.assertValid(try XCTUnwrap(unreadable.json["error"]), schema: errorSchema)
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

    private func machinesByName(_ reply: CLIBinaryHarness.Reply) throws -> [String: [String: Any]] {
        let machines = try XCTUnwrap(reply.result["machines"] as? [[String: Any]])
        var byName: [String: [String: Any]] = [:]
        for machine in machines {
            guard let name = machine["name"] as? String else {
                continue
            }
            byName[name] = machine
        }
        return byName
    }

    private func assertMatchesResultSchema(
        _ harness: CLIBinaryHarness, _ reply: CLIBinaryHarness.Reply
    ) async throws {
        let schema = try await run(harness, ["schema"])
        let commands = try XCTUnwrap(schema.result["commands"] as? [[String: Any]])
        let command = try XCTUnwrap(commands.first { ($0["words"] as? [String]) == ["images", "list"] })
        let resultSchema = try XCTUnwrap(command["resultSchema"] as? [String: Any])
        ControlJSONSchemaCheck.assertValid(reply.result, schema: resultSchema)
    }

    private func prepareWorld(_ rig: SlotRig) async throws {
        rig.world.settings[pool: .macOS, \.virtualMachine] = .virtualMachine("mac-template")
        rig.world.settings[pool: .linux, \.virtualMachine] = .virtualMachine("linux-template")
        try rig.report(applied: 0, running: 0)
    }

    /// Pool templates, a runner clone, and specs so `images list` can name system and size.
    private func seedInventory(_ rig: SlotRig) async throws {
        let library = rig.world.selectedLibrary
        rig.world.host.libraries[library, default: [:]]["mac-template"] = .stopped
        rig.world.host.libraries[library, default: [:]]["linux-template"] = .stopped
        rig.world.host.libraries[library, default: [:]]["mac-template-1"] = .running
        rig.world.host.running.append(ManualMachineID(library: library, name: "mac-template-1"))
        rig.world.host.specs["mac-template"] = GuestSpec(os: .macOS, cpuCount: 3, memoryBytes: 4 << 30)
        rig.world.host.specs["linux-template"] = GuestSpec(os: .linux, cpuCount: 2, memoryBytes: 4 << 30)
        rig.world.host.specs["mac-template-1"] = GuestSpec(os: .macOS, cpuCount: 3, memoryBytes: 4 << 30)
        rig.world.host.specs["linux-1"] = GuestSpec(os: .linux, cpuCount: 2, memoryBytes: 4 << 30)
        rig.world.host.specs["lab-2"] = GuestSpec(os: .macOS, cpuCount: 4, memoryBytes: 8 << 30)
        let listed = try await rig.run("vm", "list")
        XCTAssertEqual(listed.exit, 0, "vm list records the other library so images list can see it")
    }
}
