import ControlProtocol
import Foundation
import VirtualMachineDomain
import XCTest

/// The VM layout convention through the shipped helper: `help layout`, `schema`, `layout check` and `layout plan`.
@MainActor
final class CLIBinaryHarnessLayoutTests: LayoutHarnessTestCase {
    func testHelpLayoutPrintsTheConventionWithTheAppClosed() async throws {
        let binary = try CLIBinaryHarness.requireBinary()
        let offline = CLIBinaryHarness(binary: binary, socketPath: nil)
        let reply = try await offline.run(["help", "layout"], socketPath: .some(nil))
        CLIEnvelope.assertValid(reply)
        XCTAssertEqual(reply.exit, 0, reply.stdoutText)
        XCTAssertEqual(reply.result["topic"] as? String, "layout")
        XCTAssertNil(reply.result["command"], "layout is a topic, not a command")
        let text = try XCTUnwrap(reply.result["text"] as? String)
        for needle in ["<role>-<os>-<NN>", "dev-lnx-01", "ci-mac-01", "git worktrees", "agt-", "two", "layout check", "layout plan --dry-run"] {
            XCTAssertTrue(text.contains(needle), "help layout no longer says \(needle):\n\(text)")
        }
        let convention = try XCTUnwrap(reply.result["layout"] as? [String: Any])
        XCTAssertEqual(convention["name"] as? String, "<role>-<os>-<NN>")
        XCTAssertEqual(convention["macOSGuestLimit"] as? Int, 2)
        XCTAssertEqual((convention["roles"] as? [[String: Any]])?.compactMap { $0["role"] as? String }, ["dev", "ci", "agt"])
        try await assertMatchesResultSchema(offline, reply, command: ["help"])
    }

    func testPlainHelpPointsAtTheLayoutTopicAndListsBothCommands() async throws {
        let binary = try CLIBinaryHarness.requireBinary()
        let offline = CLIBinaryHarness(binary: binary, socketPath: nil)
        let reply = try await offline.run(["help"], socketPath: .some(nil))
        CLIEnvelope.assertValid(reply)
        let text = try XCTUnwrap(reply.result["text"] as? String)
        XCTAssertTrue(text.contains("tartelet help layout"), text)
        XCTAssertTrue(text.contains("<role>-<os>-<NN>"), text)
        XCTAssertNil(reply.result["topic"])
        let names = (reply.result["commands"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }
        XCTAssertTrue(names.contains("layout check"))
        XCTAssertTrue(names.contains("layout plan"))
        let one = try await offline.run(["help", "layout", "plan"], socketPath: .some(nil))
        XCTAssertEqual(one.result["command"] as? String, "layout plan")
        XCTAssertTrue((one.result["text"] as? String ?? "").contains("--dry-run"))
    }

    func testSchemaCarriesTheConventionAndDocumentsBothCommands() async throws {
        let binary = try CLIBinaryHarness.requireBinary()
        let offline = CLIBinaryHarness(binary: binary, socketPath: nil)
        let schema = try await offline.run(["schema"], socketPath: .some(nil))
        CLIEnvelope.assertValid(schema)
        let convention = try XCTUnwrap(schema.result["layout"] as? [String: Any])
        XCTAssertEqual(convention["name"] as? String, "<role>-<os>-<NN>")
        XCTAssertEqual((convention["systems"] as? [[String: Any]])?.compactMap { $0["code"] as? String }, ["mac", "lnx"])
        XCTAssertFalse((convention["minimalLayout"] as? [String] ?? []).isEmpty)
        try await assertMatchesResultSchema(offline, schema, command: ["schema"])

        let commands = try XCTUnwrap(schema.result["commands"] as? [[String: Any]])
        let check = try XCTUnwrap(commands.first { ($0["words"] as? [String]) == ["layout", "check"] })
        XCTAssertEqual(check["writes"] as? Bool, false)
        XCTAssertNotNil(check["resultSchema"] as? [String: Any])
        XCTAssertEqual((check["errors"] as? [[String: Any]])?.compactMap { $0["code"] as? String }.contains("tartMissing"), true)
        let plan = try XCTUnwrap(commands.first { ($0["words"] as? [String]) == ["layout", "plan"] })
        XCTAssertEqual(plan["writes"] as? Bool, false, "a plan writes nothing, so a read-only caller may ask for one")
        XCTAssertEqual((plan["flags"] as? [[String: Any]])?.compactMap { $0["name"] as? String }, ["--dry-run"])
    }

    func testLayoutCheckReportsThisMacAndExitsZeroWithFindings() async throws {
        let (rig, harness) = try await started()
        try await seedOldNames(rig)
        let saves = rig.world.manualStore.saves

        let reply = try await run(harness, ["layout", "check"])
        XCTAssertEqual(reply.exit, 0, "old names are a finding, never a failure: \(reply.stdoutText)")
        XCTAssertEqual(reply.json["ok"] as? Bool, true)
        XCTAssertEqual(rig.world.manualStore.saves, saves, "layout check adds nothing to the manual VM list")
        try await assertMatchesResultSchema(harness, reply, command: ["layout", "check"])

        XCTAssertEqual(reply.result["convention"] as? String, "<role>-<os>-<NN>")
        XCTAssertEqual(reply.result["follows"] as? Bool, false)
        XCTAssertEqual(reply.result["missing"] as? [String], ["dev", "ci"])
        let unnamed = try XCTUnwrap(reply.result["nonConforming"] as? [[String: Any]])
        XCTAssertEqual(
            unnamed.compactMap { $0["name"] as? String },
            ["base", "ci-mac", "lab-2", "linux-1", "linux-template", "mac-template", "qa-1"],
            "the runner clone is a per-job copy and is not judged"
        )
        let byName = Dictionary(uniqueKeysWithValues: unnamed.map { ($0["name"] as? String ?? "", $0) })
        XCTAssertEqual(byName["mac-template"]?["suggestion"] as? String, "ci-mac-02")
        XCTAssertEqual(byName["mac-template"]?["use"] as? String, "poolTemplate")
        XCTAssertEqual(byName["mac-template"]?["system"] as? String, "darwin")
        XCTAssertEqual(byName["linux-1"]?["suggestion"] as? String, "dev-lnx-01")
        XCTAssertEqual(byName["qa-1"]?["system"] as? String, "other")
        XCTAssertNil(byName["qa-1"]?["suggestion"], "a launcher VM's system is unknown, so no name is invented")

        let seats = try XCTUnwrap(reply.result["macOS"] as? [String: Any])
        XCTAssertEqual(seats["limit"] as? Int, 2)
        XCTAssertEqual(seats["seats"] as? Int, 3)
        XCTAssertEqual(seats["overLimit"] as? Bool, true)
        XCTAssertEqual(seats["holders"] as? [String], ["ci-mac", "lab-2", "mac-template"])
    }

    func testLayoutCheckCountsAConformingNameAsConformingAndFindsNoRoleMissing() async throws {
        let (rig, harness) = try await started()
        let library = rig.world.selectedLibrary
        rig.world.settings[pool: .macOS, \.virtualMachine] = .virtualMachine("ci-mac-01")
        for name in ["dev-mac-01", "ci-mac-01", "agt-lnx-01"] {
            rig.world.host.libraries[library, default: [:]][name] = .stopped
        }
        rig.world.host.specs["dev-mac-01"] = GuestSpec(os: .macOS, cpuCount: 4, memoryBytes: 8 << 30)
        rig.world.host.specs["ci-mac-01"] = GuestSpec(os: .macOS, cpuCount: 4, memoryBytes: 8 << 30)
        rig.world.host.specs["agt-lnx-01"] = GuestSpec(os: .linux, cpuCount: 2, memoryBytes: 4 << 30)
        try await rig.world.manualMachines.addReference(library: library, name: "dev-mac-01")
        try await rig.world.manualMachines.addReference(library: library, name: "agt-lnx-01")

        let reply = try await run(harness, ["layout", "check"])
        XCTAssertEqual(reply.exit, 0, reply.stdoutText)
        let unnamed = try XCTUnwrap(reply.result["nonConforming"] as? [[String: Any]])
        let conforming = try XCTUnwrap(reply.result["conforming"] as? [String])
        XCTAssertTrue(conforming.contains("dev-mac-01"))
        XCTAssertTrue(conforming.contains("ci-mac-01"))
        XCTAssertEqual(
            unnamed.compactMap { $0["name"] as? String }.filter { ["dev-mac-01", "ci-mac-01", "agt-lnx-01"].contains($0) }, [],
            "a conforming name is never listed as a finding"
        )
        XCTAssertEqual(reply.result["missing"] as? [String], [])
        XCTAssertEqual(reply.result["follows"] as? Bool, false, "the rig's old names are still findings")
    }

    func testLayoutPlanDryRunListsRenamesAndWritesNothing() async throws {
        let (rig, harness) = try await started()
        try await seedOldNames(rig)
        let saves = rig.world.manualStore.saves
        let libraries = rig.world.host.libraries

        let reply = try await run(harness, ["layout", "plan", "--dry-run"])
        XCTAssertEqual(reply.exit, 0, reply.stdoutText)
        XCTAssertEqual(reply.result["dryRun"] as? Bool, true)
        XCTAssertEqual(reply.result["nothingToDo"] as? Bool, false)
        XCTAssertEqual(rig.world.manualStore.saves, saves, "layout plan saves nothing")
        XCTAssertEqual(rig.world.host.libraries, libraries, "layout plan renames and creates nothing")
        try await assertMatchesResultSchema(harness, reply, command: ["layout", "plan"])

        let renames = try XCTUnwrap(reply.result["renames"] as? [[String: Any]])
        let byFrom = Dictionary(uniqueKeysWithValues: renames.map { ($0["from"] as? String ?? "", $0) })
        XCTAssertEqual(byFrom["mac-template"]?["to"] as? String, "ci-mac-02")
        XCTAssertTrue((byFrom["mac-template"]?["references"] as? String ?? "").contains("pool"))
        XCTAssertEqual(byFrom["linux-1"]?["to"] as? String, "dev-lnx-01")
        XCTAssertNil(byFrom["qa-1"], "no system is known for a launcher VM")
        XCTAssertEqual((reply.result["create"] as? [[String: Any]])?.count, 0, "the renames already give the Mac a dev VM and a ci template")
        let notes = try XCTUnwrap(reply.result["notes"] as? [String])
        XCTAssertTrue(notes.contains { $0.contains("qa-1") }, "\(notes)")
    }

    func testLayoutPlanWithoutDryRunIsAUsageErrorBecauseThereIsNoWriteModeYet() async throws {
        let (_, harness) = try await started()
        let reply = try await run(harness, ["layout", "plan"])
        XCTAssertEqual(reply.exit, 2, reply.stdoutText)
        XCTAssertEqual(reply.code, "usage")
        XCTAssertTrue((reply.error?["message"] as? String ?? "").contains("--dry-run"))
    }

    func testLayoutCommandsEndWithTheSameErrorsAsImagesList() async throws {
        let (rig, harness) = try await started()
        try await seedOldNames(rig)
        let schema = try await run(harness, ["schema"])
        let commands = try XCTUnwrap(schema.result["commands"] as? [[String: Any]])
        let errorSchema = try XCTUnwrap(commands.first { ($0["words"] as? [String]) == ["layout", "check"] }?["errorSchema"] as? [String: Any])

        rig.world.host.tartMissing = true
        for argv in [["layout", "check"], ["layout", "plan", "--dry-run"]] {
            let missing = try await run(harness, argv)
            XCTAssertEqual(missing.exit, 1, argv.joined(separator: " "))
            XCTAssertEqual(missing.code, "tartMissing")
            ControlJSONSchemaCheck.assertValid(try XCTUnwrap(missing.json["error"]), schema: errorSchema)
        }
    }
}
