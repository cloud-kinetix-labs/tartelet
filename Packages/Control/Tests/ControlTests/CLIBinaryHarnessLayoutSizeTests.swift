import ControlProtocol
import Foundation
import VirtualMachineDomain
import XCTest

/// `layout size` through the shipped helper: the proposal for the served Mac, its flags and errors, and that it writes nothing.
@MainActor
final class CLIBinaryHarnessLayoutSizeTests: LayoutHarnessTestCase {
    func testLayoutSizeWithNoHistoryProposesFromDefaultsAndWritesNothing() async throws {
        let (rig, harness) = try await started()
        try await seedOldNames(rig)
        let saves = rig.world.manualStore.saves
        let libraries = rig.world.host.libraries
        let counts = RunnerPool.allCases.map { rig.world.settings[pool: $0, \.numberOfVirtualMachines] }
        let presets = try await run(harness, ["slots", "preset", "list"]).result["presets"] as? [[String: Any]]

        let reply = try await run(harness, ["layout", "size"])
        XCTAssertEqual(reply.exit, 0, reply.stdoutText)
        try await assertMatchesResultSchema(harness, reply, command: ["layout", "size"])
        XCTAssertEqual(reply.result["basis"] as? String, "defaults")
        XCTAssertEqual(reply.result["dryRun"] as? Bool, false)
        XCTAssertEqual(reply.result["targetQueueP90Seconds"] as? Int, 120)
        let host = try XCTUnwrap(reply.result["host"] as? [String: Any])
        XCTAssertEqual(host["cpus"] as? Int, 18, "the served host's cores")
        XCTAssertEqual(host["memoryGiB"] as? Int, 36)
        XCTAssertEqual(host["overCommitted"] as? Bool, false)
        let budget = try XCTUnwrap(reply.result["budget"] as? [String: Any])
        XCTAssertEqual(budget["memoryCeilingGiB"] as? Int, 24, "36 GiB less the 12 GiB reserve is lower than 70%")
        XCTAssertEqual(budget["vcpus"] as? Int, 14)
        let defaults = (reply.result["defaults"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }
        XCTAssertTrue(defaults.contains("memoryComfortShare"), "\(defaults)")
        XCTAssertEqual(reply.result["figures"] as? [[String: Any]] as NSArray?, [] as NSArray, "no history, so no measured figure")
        let commands = (reply.result["commands"] as? [[String: Any]] ?? []).compactMap { $0["command"] as? String }
        XCTAssertFalse(commands.isEmpty)
        XCTAssertTrue(commands.allSatisfy { $0.hasPrefix("tartelet ") }, "\(commands)")
        let next = (reply.result["next"] as? [[String: Any]] ?? []).compactMap { $0["command"] as? String }
        XCTAssertEqual(next.first, "tartelet analytics host --since 7d")

        XCTAssertEqual(rig.world.manualStore.saves, saves, "layout size saves nothing")
        XCTAssertEqual(rig.world.host.libraries, libraries, "layout size creates nothing")
        XCTAssertEqual(RunnerPool.allCases.map { rig.world.settings[pool: $0, \.numberOfVirtualMachines] }, counts, "pool counts are untouched")
        let after = try await run(harness, ["slots", "preset", "list"]).result["presets"] as? [[String: Any]]
        XCTAssertEqual(after?.count, presets?.count, "no preset was saved")
    }

    func testMachinesInAnotherLibraryAreNeverPlannedWhateverTheirNames() async throws {
        let (rig, harness) = try await started()
        let library = rig.world.selectedLibrary
        let scratch = "/Users/runner/scratch/.tart"
        rig.world.host.libraries[library, default: [:]]["dev-mac-02"] = .stopped
        rig.world.host.libraries[scratch, default: [:]]["scratch-run"] = .running
        rig.world.host.running.append(ManualMachineID(library: scratch, name: "scratch-run"))
        for name in ["agt-mac-01", "ci-mac-01", "dev-mac-01"] {
            rig.world.host.libraries[scratch, default: [:]][name] = .stopped
        }
        for name in ["dev-mac-02", "scratch-run", "agt-mac-01", "ci-mac-01", "dev-mac-01"] {
            rig.world.host.specs[name] = GuestSpec(os: .macOS, cpuCount: 4, memoryBytes: 8 << 30)
        }
        let listed = try await run(harness, ["vm", "list"])
        XCTAssertEqual(listed.exit, 0, "vm list records the other library so the layout read can see it")

        let reply = try await run(harness, ["layout", "size"])
        XCTAssertEqual(reply.exit, 0, reply.stdoutText)
        let commands = (reply.result["commands"] as? [[String: Any]] ?? []).compactMap { $0["command"] as? String }
        let roles = reply.result["roles"] as? [[String: Any]] ?? []
        XCTAssertTrue(commands.contains("tartelet slots role add dev-mac-02"), "\(commands)")
        for name in ["agt-mac-01", "ci-mac-01", "dev-mac-01"] {
            XCTAssertFalse(commands.contains { $0.contains(name) }, "\(name): \(commands)")
            XCTAssertFalse(roles.contains { ($0["existing"] as? [String] ?? []).contains(name) }, "\(name): \(roles)")
        }
        XCTAssertFalse(roles.contains { $0["role"] as? String == "agt" }, "\(roles)")
    }

    func testTheHostKeepsCPUAndMemoryForTheStagesItRunsWhenTheProjectNeedsIt() async throws {
        let (_, harness) = try await started()
        let plain = try await run(harness, ["layout", "size"])
        let reply = try await run(harness, ["layout", "size", "--needs", "hypervisor"])
        XCTAssertEqual(reply.exit, 0, reply.stdoutText)
        try await assertMatchesResultSchema(harness, reply, command: ["layout", "size"])
        XCTAssertEqual((reply.result["host"] as? [String: Any])?["where"] as? String, "host")
        let stages = try XCTUnwrap(reply.result["hostStages"] as? [String: Any])
        XCTAssertEqual(stages["traits"] as? [String], ["hypervisor"])
        let budget = try XCTUnwrap(reply.result["budget"] as? [String: Any])
        let before = try XCTUnwrap(plain.result["budget"] as? [String: Any])
        XCTAssertGreaterThan(budget["hostVCPUs"] as? Int ?? 0, 0, "the host keeps CPU for its own stages")
        XCTAssertEqual(
            (budget["vcpus"] as? Int ?? 0) + (budget["hostVCPUs"] as? Int ?? 0), before["vcpus"] as? Int,
            "taken off the budget before any guest"
        )
        XCTAssertNil(plain.result["hostStages"], "without --needs or --project there are no host stages")
    }

    func testTheFlagsChangeTheProposalAndAreChecked() async throws {
        let (_, harness) = try await started()
        let target = try await run(harness, ["layout", "size", "--target-queue-p90", "30", "--dry-run"])
        XCTAssertEqual(target.exit, 0, target.stdoutText)
        XCTAssertEqual(target.result["targetQueueP90Seconds"] as? Int, 30)
        XCTAssertEqual(target.result["dryRun"] as? Bool, true)

        let share = try await run(harness, ["layout", "size", "--dev-share", "0.5"])
        XCTAssertEqual(share.exit, 0, share.stdoutText)
        XCTAssertTrue((share.result["defaults"] as? [[String: Any]] ?? []).contains { $0["name"] as? String == "devShare" })

        for bad in ["0.95", "0", "abc", "-1"] {
            let reply = try await run(harness, ["layout", "size", "--dev-share", bad])
            XCTAssertEqual(reply.exit, 2, "--dev-share \(bad): \(reply.stdoutText)")
            XCTAssertEqual(reply.code, "usage")
        }
        let zero = try await run(harness, ["layout", "size", "--target-queue-p90", "0"])
        XCTAssertEqual(zero.exit, 2, zero.stdoutText)
    }

    func testSchemaDocumentsTheCommandAndHelpPointsAtIt() async throws {
        let binary = try CLIBinaryHarness.requireBinary()
        let offline = CLIBinaryHarness(binary: binary, socketPath: nil)
        let schema = try await offline.run(["schema"], socketPath: .some(nil))
        let commands = try XCTUnwrap(schema.result["commands"] as? [[String: Any]])
        let size = try XCTUnwrap(commands.first { ($0["words"] as? [String]) == ["layout", "size"] })
        XCTAssertEqual(size["writes"] as? Bool, false, "sizing proposes and never writes, so a read-only caller may ask")
        XCTAssertEqual((size["flags"] as? [[String: Any]])?.compactMap { $0["name"] as? String }, ["--dry-run", "--target-queue-p90", "--dev-share", "--needs", "--project"])
        XCTAssertNotNil(size["resultSchema"] as? [String: Any])

        let help = try await offline.run(["help", "layout"], socketPath: .some(nil))
        let text = try XCTUnwrap(help.result["text"] as? String)
        XCTAssertTrue(text.contains("layout size"), text)
        let one = try await offline.run(["help", "layout", "size"], socketPath: .some(nil))
        XCTAssertTrue((one.result["text"] as? String ?? "").contains("--target-queue-p90"))
    }

    func testLayoutSizeEndsWithTheSameErrorsAsImagesList() async throws {
        let (rig, harness) = try await started()
        rig.world.host.tartMissing = true
        let missing = try await run(harness, ["layout", "size"])
        XCTAssertEqual(missing.exit, 1, missing.stdoutText)
        XCTAssertEqual(missing.code, "tartMissing")
    }

    func testMCPInstructionsPointAtSizingAndTheToolIsReadOnly() async throws {
        let binary = try CLIBinaryHarness.requireBinary()
        let (rig, _) = try await started()
        let mcp = MCPBinaryHarness(binary: binary, socketPath: rig.socket)
        try await Self.offMain { try mcp.start() }
        defer { mcp.stop() }
        let initialized = try await Self.offMain {
            try mcp.request("initialize", params: [
                "protocolVersion": "2024-11-05", "capabilities": [:] as [String: Any],
                "clientInfo": ["name": "tartelet-layout-harness", "version": "1"]
            ])
        }
        let instructions = try XCTUnwrap(initialized["instructions"] as? String)
        for needle in ["layout size", "layout_size", "Size a new Mac", "docs/layout.md", "analytics host", "allocation check"] {
            XCTAssertTrue(instructions.contains(needle), "the MCP instructions no longer say \(needle):\n\(instructions)")
        }
        let tools = try await Self.offMain { try mcp.listTools() }
        let tool = try XCTUnwrap(tools.first { $0["name"] as? String == "layout_size" })
        XCTAssertEqual((tool["annotations"] as? [String: Any])?["readOnlyHint"] as? Bool, true)
        let properties = try XCTUnwrap((tool["inputSchema"] as? [String: Any])?["properties"] as? [String: Any])
        XCTAssertNotNil(properties["targetQueueP90"])
        XCTAssertNotNil(properties["devShare"])
        let called = try await Self.offMain { try mcp.call("layout_size", arguments: ["targetQueueP90": 60]) }
        XCTAssertTrue(called.ok, called.text)
        XCTAssertEqual(called.result["targetQueueP90Seconds"] as? Int, 60)
    }
}
