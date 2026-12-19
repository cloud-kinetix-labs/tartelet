import ControlProtocol
import Foundation
import VirtualMachineDomain
import VirtualMachineTestSupport
import XCTest

/// Manual and launcher VM CRUD through the shipped `tartelet` binary.
@MainActor
final class VMCRUDHarnessTests: XCTestCase {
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
        rig.world.host.libraries[rig.world.selectedLibrary, default: [:]]["desk"] = .stopped
        rig.world.settings[pool: .macOS, \.virtualMachine] = .virtualMachine("mac-template")
        rig.world.settings[pool: .linux, \.virtualMachine] = .virtualMachine("linux-template")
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

    func testAddCopyAndRemoveAManualVMThroughTheCLIBinary() async throws {
        let (rig, harness) = try await started()

        let added = try await run(harness, ["vm", "add", "desk"])
        XCTAssertEqual(added.exit, 0, added.stdoutText)
        XCTAssertEqual(added.result["alreadyPresent"] as? Bool, false)
        XCTAssertEqual((added.result["machine"] as? [String: Any])?["name"] as? String, "desk")
        XCTAssertEqual((added.result["machine"] as? [String: Any])?["ownership"] as? String, "external")
        XCTAssertTrue(rig.world.manualMachines.machines.contains { $0.id.name == "desk" }, "Settings reads the same list")

        let listed = try await run(harness, ["vm", "list"])
        let names = (listed.result["machines"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }
        XCTAssertTrue(names.contains("desk"))

        let again = try await run(harness, ["vm", "add", "desk"])
        XCTAssertEqual(again.exit, 0)
        XCTAssertEqual(again.result["alreadyPresent"] as? Bool, true)

        let dryAdd = try await run(harness, ["vm", "add", "desk-preview", "--dry-run"])
        XCTAssertEqual(dryAdd.exit, 1)
        XCTAssertEqual(dryAdd.code, "unknownMachine")

        rig.world.host.libraries[rig.world.selectedLibrary, default: [:]]["desk-preview"] = .stopped
        let previewAdd = try await run(harness, ["vm", "add", "desk-preview", "--dry-run"])
        XCTAssertEqual(previewAdd.exit, 0, previewAdd.stdoutText)
        XCTAssertEqual(previewAdd.result["dryRun"] as? Bool, true)
        XCTAssertFalse(rig.world.manualMachines.machines.contains { $0.id.name == "desk-preview" })

        let dryCopy = try await run(harness, ["vm", "copy", "base", "--as", "desk-copy", "--dry-run"])
        XCTAssertEqual(dryCopy.exit, 0, dryCopy.stdoutText)
        XCTAssertEqual(dryCopy.result["dryRun"] as? Bool, true)
        XCTAssertNil(rig.world.host.libraries[rig.world.selectedLibrary]?["desk-copy"])

        let copied = try await run(harness, ["vm", "copy", "base", "--as", "desk-copy"])
        XCTAssertEqual(copied.exit, 0, copied.stdoutText)
        XCTAssertEqual(copied.result["name"] as? String, "desk-copy")
        XCTAssertEqual(copied.result["ownership"] as? String, "persistentCopy")
        XCTAssertEqual(copied.result["dryRun"] as? Bool, false)

        let dryRemove = try await run(harness, ["vm", "remove", "desk", "--dry-run"])
        XCTAssertEqual(dryRemove.exit, 0)
        XCTAssertEqual(dryRemove.result["files"] as? String, "kept")
        XCTAssertEqual(dryRemove.result["dryRun"] as? Bool, true)
        XCTAssertTrue(rig.world.manualMachines.machines.contains { $0.id.name == "desk" })

        let removed = try await run(harness, ["vm", "remove", "desk"])
        XCTAssertEqual(removed.exit, 0, removed.stdoutText)
        XCTAssertEqual(removed.result["files"] as? String, "kept")
        XCTAssertEqual(rig.world.host.libraries[rig.world.selectedLibrary]?["desk"], .stopped, "files stay on disk")
        XCTAssertFalse(rig.world.manualMachines.machines.contains { $0.id.name == "desk" })

        let missing = try await run(harness, ["vm", "remove", "desk"])
        XCTAssertEqual(missing.exit, 2)
        XCTAssertEqual(missing.code, "notFound")
    }

    func testLauncherCommandsCanBeAddedReadSetAndThenUsedByStartAndStop() async throws {
        let (rig, harness) = try await started()
        let machine = LauncherMachine(
            name: "lab-vm", startCommand: "lab-vm up", stopCommand: "lab-vm down", statusCommand: "lab-vm status",
            cpuCount: 2, memoryBytes: 4 << 30
        )
        rig.world.launcher.add(machine)

        let added = try await run(harness, [
            "vm", "add", "lab-vm", "--launcher", "--start", "lab-vm up", "--stop", "lab-vm down", "--status", "lab-vm status",
            "--cpus", "2", "--memory", "4"
        ])
        XCTAssertEqual(added.exit, 0, added.stdoutText)
        XCTAssertEqual((added.result["machine"] as? [String: Any])?["ownership"] as? String, "launcher")

        let read = try await run(harness, ["vm", "launcher", "lab-vm"])
        XCTAssertEqual(read.exit, 0)
        XCTAssertEqual(read.result["start"] as? String, "lab-vm up")
        XCTAssertEqual(read.result["stop"] as? String, "lab-vm down")

        let updated = LauncherMachine(
            name: "lab-vm", startCommand: "lab-vm boot", stopCommand: "lab-vm halt", statusCommand: "lab-vm status",
            cpuCount: 2, memoryBytes: 4 << 30
        )
        rig.world.launcher.add(updated)
        let drySet = try await run(harness, ["vm", "launcher", "lab-vm", "--start", "lab-vm boot", "--dry-run"])
        XCTAssertEqual(drySet.exit, 0, drySet.stdoutText)
        XCTAssertEqual(drySet.result["start"] as? String, "lab-vm boot")
        XCTAssertEqual(drySet.result["dryRun"] as? Bool, true)
        XCTAssertEqual(rig.world.manualMachines.launcherNamed("lab-vm")?.startCommand, "lab-vm up")

        let set = try await run(harness, ["vm", "launcher", "lab-vm", "--start", "lab-vm boot", "--stop", "lab-vm halt"])
        XCTAssertEqual(set.exit, 0, set.stdoutText)
        XCTAssertEqual(set.result["start"] as? String, "lab-vm boot")

        let startedVM = try await run(harness, ["vm", "start", "lab-vm"])
        XCTAssertEqual(startedVM.exit, 0, startedVM.stdoutText)
        XCTAssertTrue(rig.world.launcher.ran.contains("lab-vm boot"))
        XCTAssertFalse(rig.world.launcher.ran.contains("lab-vm up"))

        let stopped = try await run(harness, ["vm", "stop", "lab-vm"])
        XCTAssertEqual(stopped.exit, 0, stopped.stdoutText)
        XCTAssertTrue(rig.world.launcher.ran.contains("lab-vm halt"))
    }

    func testProtectRefusesRemoveUntilTheMarkIsClearedAndTheMarkSurvivesARestart() async throws {
        let (rig, harness) = try await started()

        let on = try await run(harness, ["vm", "protect", "ci-mac", "on"])
        XCTAssertEqual(on.exit, 0, on.stdoutText)
        XCTAssertEqual(on.result["protected"] as? Bool, true)

        let again = try await run(harness, ["vm", "protect", "ci-mac", "on"])
        XCTAssertEqual(again.exit, 0)
        XCTAssertEqual(again.result["protected"] as? Bool, true)

        let listed = try await run(harness, ["vm", "list"])
        let row = (listed.result["machines"] as? [[String: Any]] ?? []).first { $0["name"] as? String == "ci-mac" }
        XCTAssertEqual(row?["protected"] as? Bool, true)

        let refused = try await run(harness, ["vm", "remove", "ci-mac"])
        XCTAssertEqual(refused.exit, 1)
        XCTAssertEqual(refused.code, "protected")
        XCTAssertTrue(rig.world.manualMachines.machines.contains { $0.id.name == "ci-mac" })

        let dry = try await run(harness, ["vm", "remove", "ci-mac", "--dry-run"])
        XCTAssertEqual(dry.exit, 1)
        XCTAssertEqual(dry.code, "protected")

        let relaunched = ManualMachines(
            host: rig.world.host, store: rig.world.manualStore, admission: rig.world.manualAdmission,
            selectedLibrary: { rig.world.selectedLibrary }, reservedNames: { [] },
            launcherHost: rig.world.launcher, launcherStore: rig.world.launcherStore, protectionStore: rig.world.protectionStore
        )
        await relaunched.refresh()
        XCTAssertTrue(relaunched.isProtected("ci-mac"))
        XCTAssertEqual(relaunched.machine(ManualMachineID(library: rig.world.selectedLibrary, name: "ci-mac"))?.isProtected, true)

        let off = try await run(harness, ["vm", "protect", "ci-mac", "off"])
        XCTAssertEqual(off.exit, 0)
        XCTAssertEqual(off.result["protected"] as? Bool, false)
        let offAgain = try await run(harness, ["vm", "protect", "ci-mac", "off"])
        XCTAssertEqual(offAgain.exit, 0)

        let report = try await run(harness, ["vm", "protect", "ci-mac"])
        XCTAssertEqual(report.exit, 0)
        XCTAssertEqual(report.result["protected"] as? Bool, false)

        let template = try await run(harness, ["vm", "protect", "mac-template", "on"])
        XCTAssertEqual(template.exit, 0, template.stdoutText)
        XCTAssertEqual(template.result["protected"] as? Bool, true)
        let dryProtect = try await run(harness, ["vm", "protect", "mac-template", "off", "--dry-run"])
        XCTAssertEqual(dryProtect.exit, 0)
        XCTAssertEqual(dryProtect.result["protected"] as? Bool, false)
        XCTAssertEqual(dryProtect.result["dryRun"] as? Bool, true)
        let stillOn = try await run(harness, ["vm", "protect", "mac-template"])
        XCTAssertEqual(stillOn.result["protected"] as? Bool, true)
    }

    func testRemoveRefusesARoleHoldingASeatAndASavedPoolTemplate() async throws {
        let (rig, harness) = try await started()
        try await rig.standardSetup()
        let seated = try await run(harness, ["slots", "set", "--pool", "1", "--vm", "ci-mac"])
        XCTAssertEqual(seated.exit, 0, seated.stdoutText)

        let role = try await run(harness, ["vm", "remove", "ci-mac"])
        XCTAssertEqual(role.exit, 1)
        XCTAssertEqual(role.code, "roleInPlan")
        XCTAssertTrue(rig.world.manualMachines.machines.contains { $0.id.name == "ci-mac" })

        rig.world.host.libraries[rig.world.selectedLibrary, default: [:]]["mac-template"] = .stopped
        try await rig.world.manualMachines.addReference(library: rig.world.selectedLibrary, name: "mac-template")
        let template = try await run(harness, ["vm", "remove", "mac-template"])
        XCTAssertEqual(template.exit, 1)
        XCTAssertEqual(template.code, "templateInUse")
    }

    func testDuplicateUnknownMachineAndInvalidLauncherAreRefusedAndChangeNothing() async throws {
        let (rig, harness) = try await started()

        let unknown = try await run(harness, ["vm", "add", "no-such-machine"])
        XCTAssertEqual(unknown.exit, 1)
        XCTAssertEqual(unknown.code, "unknownMachine")

        let added = try await run(harness, ["vm", "add", "desk"])
        XCTAssertEqual(added.exit, 0)
        rig.world.launcher.add(.example("desk"))
        let duplicate = try await run(harness, [
            "vm", "add", "desk", "--launcher", "--start", "x", "--stop", "y", "--status", "z"
        ])
        XCTAssertEqual(duplicate.exit, 1)
        XCTAssertEqual(duplicate.code, "duplicate")
        XCTAssertEqual(rig.world.manualMachines.machines.filter { $0.id.name == "desk" }.count, 1)

        let invalid = try await run(harness, [
            "vm", "add", "blank-vm", "--launcher", "--start", " ", "--stop", "y", "--status", "z"
        ])
        XCTAssertEqual(invalid.exit, 1)
        XCTAssertEqual(invalid.code, "invalidLauncher")
        XCTAssertNil(rig.world.manualMachines.launcherNamed("blank-vm"))

        let hiddenHost = try await run(harness, ["vm", "add", "qa-1"])
        XCTAssertEqual(hiddenHost.exit, 1)
        XCTAssertEqual(hiddenHost.code, "hiddenByLauncher")
    }

    func testNewCommandRepliesMatchTheSchemas() async throws {
        let (_, harness) = try await started()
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
            if reply.ok {
                let schema = try XCTUnwrap(command["resultSchema"] as? [String: Any], name)
                ControlJSONSchemaCheck.assertValid(try XCTUnwrap(reply.json["result"]), schema: schema)
            } else {
                let schema = try XCTUnwrap(command["errorSchema"] as? [String: Any], name)
                ControlJSONSchemaCheck.assertValid(try XCTUnwrap(reply.json["error"]), schema: schema)
            }
        }

        try await check(["vm", "add", "desk"], command: "vm add")
        try await check(["vm", "add", "no-such-machine"], command: "vm add")
        try await check(["vm", "copy", "base", "--as", "schema-copy"], command: "vm copy")
        try await check(["vm", "copy", "base"], command: "vm copy")
        try await check(["vm", "launcher", "qa-1"], command: "vm launcher")
        try await check(["vm", "launcher", "ci-mac"], command: "vm launcher")
        try await check(["vm", "protect", "ci-mac", "on"], command: "vm protect")
        try await check(["vm", "protect", "no-such"], command: "vm protect")
        try await check(["vm", "remove", "desk", "--dry-run"], command: "vm remove")
        try await check(["vm", "remove", "ci-mac"], command: "vm remove")
        try await check(["vm", "list"], command: "vm list")
    }
}
