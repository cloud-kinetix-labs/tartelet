import ControlProtocol
import Foundation
import VirtualMachineDomain
import XCTest

/// What an operator or agent sees while choosing a name: the hints on `vm add`, `vm copy` and `slots role add`, and the
/// instructions `mcp serve` gives a connecting agent.
@MainActor
final class CLIBinaryHarnessLayoutAgentTests: LayoutHarnessTestCase {
    func testVMAddAndVMCopyHintAtAConformingNameAndNeverRefuseOne() async throws {
        let (rig, harness) = try await started()
        let library = rig.world.selectedLibrary
        rig.world.host.libraries[library, default: [:]]["desk"] = .stopped
        rig.world.host.libraries[library, default: [:]]["dev-lnx-01"] = .stopped

        let added = try await run(harness, ["vm", "add", "desk"])
        XCTAssertEqual(added.exit, 0, "a name outside the convention is still added: \(added.stdoutText)")
        let hints = try XCTUnwrap(added.result["hints"] as? [String])
        XCTAssertEqual(hints.count, 1)
        XCTAssertTrue(hints[0].contains("desk"), hints[0])
        XCTAssertTrue(hints[0].contains("<role>-<os>-<NN>"), hints[0])
        XCTAssertTrue(hints[0].contains("tartelet help layout"), hints[0])
        try await assertMatchesResultSchema(harness, added, command: ["vm", "add"])

        let followed = try await run(harness, ["vm", "add", "dev-lnx-01"])
        XCTAssertEqual(followed.exit, 0, followed.stdoutText)
        XCTAssertNil(followed.result["hints"], "a conforming name gets no hint")

        let copied = try await run(harness, ["vm", "copy", "base", "--as", "scratch"])
        XCTAssertEqual(copied.exit, 0, copied.stdoutText)
        XCTAssertTrue((copied.result["hints"] as? [String] ?? []).first?.contains("scratch") == true, copied.stdoutText)
        try await assertMatchesResultSchema(harness, copied, command: ["vm", "copy"])

        let dry = try await run(harness, ["vm", "copy", "base", "--as", "dev-mac-01", "--dry-run"])
        XCTAssertEqual(dry.exit, 0, dry.stdoutText)
        XCTAssertNil(dry.result["hints"])
    }

    func testAHintNeverSuggestsANameAnotherMachineOnTheMacAlreadyHas() async throws {
        let (rig, harness) = try await started()
        let library = rig.world.selectedLibrary
        let mac = GuestSpec(os: .macOS, cpuCount: 4, memoryBytes: 8 << 30)
        for name in ["desk", "dev-mac-01", "ci-mac-01"] {
            rig.world.host.libraries[library, default: [:]][name] = .stopped
            rig.world.host.specs[name] = mac
        }

        let added = try await run(harness, ["vm", "add", "desk"])
        let hint = try XCTUnwrap((added.result["hints"] as? [String])?.first)
        XCTAssertTrue(hint.contains("`dev-mac-02`"), "dev-mac-01 is a Tart machine on this Mac though it is not on the manual list: \(hint)")
        XCTAssertFalse(hint.contains("`dev-mac-01`"), hint)

        let copied = try await run(harness, ["vm", "copy", "base", "--as", "scratch-dev"])
        let copyHint = try XCTUnwrap((copied.result["hints"] as? [String])?.first, "a source that is not on the manual list still has a system: \(copied.stdoutText)")
        XCTAssertTrue(copyHint.contains("`dev-mac-02`"), copyHint)
        XCTAssertFalse(copyHint.contains("`dev-mac-01`"), copyHint)

        let tagged = try await run(harness, ["slots", "role", "add", "ci-mac"])
        let roleHint = try XCTUnwrap((tagged.result["hints"] as? [String])?.first)
        XCTAssertTrue(roleHint.contains("`ci-mac-02`"), "ci-mac-01 exists in the Tart library: \(roleHint)")
    }

    func testSlotsRoleAddHintsAtAConformingNameAndTagsTheRoleAnyway() async throws {
        let (_, harness) = try await started()
        let tagged = try await run(harness, ["slots", "role", "add", "ci-mac"])
        XCTAssertEqual(tagged.exit, 0, tagged.stdoutText)
        let roles = try XCTUnwrap(tagged.result["roles"] as? [[String: Any]])
        XCTAssertEqual(roles.compactMap { $0["name"] as? String }, ["ci-mac"])
        let hints = try XCTUnwrap(tagged.result["hints"] as? [String])
        XCTAssertTrue(hints.first?.contains("ci-mac") == true, "\(hints)")
        XCTAssertTrue(hints.first?.contains("ci-mac-01") == true, "a role is macOS, so the hint names a mac name: \(hints)")
        try await assertMatchesResultSchema(harness, tagged, command: ["slots", "role", "add"])

        let listed = try await run(harness, ["slots", "roles"])
        XCTAssertNil(listed.result["hints"], "only the command that tagged the role hints")
    }

    func testMCPServerInstructionsCarryTheConventionAndTheLayoutToolsAreListed() async throws {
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
        XCTAssertTrue(instructions.hasPrefix("Each tool is one tartelet control command."), instructions)
        for needle in ["<role>-<os>-<NN>", "dev-lnx-01", "git worktrees", "two macOS guests", "layout check", "layout_check", "never refused"] {
            XCTAssertTrue(instructions.contains(needle), "the MCP instructions no longer say \(needle):\n\(instructions)")
        }

        let tools = try await Self.offMain { try mcp.listTools() }
        let check = try XCTUnwrap(tools.first { $0["name"] as? String == "layout_check" })
        XCTAssertEqual((check["annotations"] as? [String: Any])?["readOnlyHint"] as? Bool, true)
        let plan = try XCTUnwrap(tools.first { $0["name"] as? String == "layout_plan" })
        XCTAssertEqual((plan["annotations"] as? [String: Any])?["readOnlyHint"] as? Bool, true)
        XCTAssertNotNil(((plan["inputSchema"] as? [String: Any])?["properties"] as? [String: Any])?["dryRun"])

        try await seedOldNames(rig)
        let checked = try await Self.offMain { try mcp.call("layout_check") }
        XCTAssertTrue(checked.ok, checked.text)
        XCTAssertEqual(checked.result["missing"] as? [String], [])
        let planned = try await Self.offMain { try mcp.call("layout_plan", arguments: ["dryRun": true]) }
        XCTAssertTrue(planned.ok, planned.text)
        XCTAssertEqual(planned.result["dryRun"] as? Bool, true)
        let refused = try await Self.offMain { try mcp.call("layout_plan") }
        XCTAssertTrue(refused.isError, refused.text)
        XCTAssertEqual(refused.code, "usage")
    }
}
