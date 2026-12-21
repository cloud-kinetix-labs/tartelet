import ControlData
import ControlProtocol
import Foundation
import VirtualMachineDomain
import XCTest

/// `tartelet mcp serve` as a subprocess: tools from the command table, calls over the control socket.
@MainActor
final class MCPCLIBinaryHarnessTests: XCTestCase {
    private var rig: SlotRig?
    private var cli: CLIBinaryHarness?
    private var mcp: MCPBinaryHarness?

    override func tearDown() async throws {
        mcp?.stop()
        mcp = nil
        rig?.stopServer()
        rig = nil
        cli = nil
        try await super.tearDown()
    }

    private struct Session {
        var rig: SlotRig
        var cli: CLIBinaryHarness
        var mcp: MCPBinaryHarness
    }

    private func started() async throws -> Session {
        let binary = try CLIBinaryHarness.requireBinary()
        let rig = try await SlotRig()
        rig.startServer()
        self.rig = rig
        let cli = CLIBinaryHarness(binary: binary, socketPath: rig.socket)
        self.cli = cli
        let mcp = MCPBinaryHarness(binary: binary, socketPath: rig.socket)
        try await Self.offMain { try mcp.start() }
        self.mcp = mcp
        return Session(rig: rig, cli: cli, mcp: mcp)
    }

    private func offlineMCP() async throws -> MCPBinaryHarness {
        let binary = try CLIBinaryHarness.requireBinary()
        let missing = "/tmp/tt-mcp-missing-\(UUID().uuidString.prefix(8)).sock"
        let mcp = MCPBinaryHarness(binary: binary, socketPath: missing)
        try await Self.offMain { try mcp.start() }
        self.mcp = mcp
        return mcp
    }

    func testMCPServeListsOneToolPerControlCommandFromSchema() async throws {
        let session = try await started()
        let schema = try await session.cli.run(["schema"])
        CLIEnvelope.assertValid(schema)
        let commands = try XCTUnwrap(schema.result["commands"] as? [[String: Any]])
        let tools = try await Self.offMain { try session.mcp.listTools() }

        let expected = commands.compactMap { command -> String? in
            guard command["cliOnly"] as? Bool != true else {
                return nil
            }
            return (command["words"] as? [String])?.joined(separator: " ")
        }
        let listed = tools.compactMap { $0["name"] as? String }
        XCTAssertEqual(Set(listed), Set(expected.map(MCPTools.name(for:))), "one tool per control command that is not CLI-only")
        XCTAssertFalse(listed.contains("mcp_serve"), "mcp serve is the server, not a tool")
        XCTAssertFalse(listed.contains("completion"), "completion prints a script, not a tool")
        MCPOpsTools.assertListed(listed)

        let byName = Dictionary(uniqueKeysWithValues: tools.compactMap { tool -> (String, [String: Any])? in
            guard let name = tool["name"] as? String else {
                return nil
            }
            return (name, tool)
        })
        for command in commands where command["cliOnly"] as? Bool != true {
            let name = (command["words"] as? [String])?.joined(separator: " ") ?? ""
            let tool = try XCTUnwrap(byName[MCPTools.name(for: name)], name)
            let description = try XCTUnwrap(tool["description"] as? String, name)
            XCTAssertFalse(description.isEmpty, name)
            XCTAssertTrue(
                description.contains(command["summary"] as? String ?? "\u{0}"),
                "\(name) description is derived from schema: \(description)"
            )
            let input = try XCTUnwrap(tool["inputSchema"] as? [String: Any], name)
            XCTAssertEqual(input["type"] as? String, "object", name)
        }

        let slotsSet = try XCTUnwrap(byName["slots_set"]?["inputSchema"] as? [String: Any])
        let properties = try XCTUnwrap(slotsSet["properties"] as? [String: Any])
        XCTAssertNotNil(properties["dryRun"], "write tools expose --dry-run")
        XCTAssertNotNil(properties["ifGeneration"], "slots writes expose --if-generation")
        XCTAssertNotNil(properties["pool"])
        try MCPOpsTools.assertInputSchemas(byName)
    }

    func testReadOnlyToolReturnsTheSameResultAsTheCLI() async throws {
        let session = try await started()
        try await prepareWorld(session.rig)

        let cliStatus = try await session.cli.run(["status"])
        CLIEnvelope.assertValid(cliStatus)
        XCTAssertEqual(cliStatus.exit, 0)

        let mcpStatus = try await Self.offMain { try session.mcp.call("status") }
        assertEnvelope(mcpStatus)
        try await assertMatchesSchema(mcpStatus, command: "status", cli: session.cli)
        XCTAssertEqual(mcpStatus.exit, cliStatus.exit)
        XCTAssertEqual(mcpStatus.ok, cliStatus.ok)
        XCTAssertEqual(mcpStatus.result as NSDictionary, cliStatus.result as NSDictionary)
        XCTAssertFalse(mcpStatus.isError)
    }

    func testWriteToolHonoursDryRunAndIfGenerationAndReturnsTheCLIEnvelope() async throws {
        let session = try await started()
        try await prepareSlots(session.rig, session.cli)

        let before = try await session.cli.run(["slots"])
        let generation = try XCTUnwrap((before.result["plan"] as? [String: Any])?["generation"] as? Int)

        let cliDry = try await session.cli.run(["slots", "set", "--pool", "1", "--dry-run"])
        CLIEnvelope.assertValid(cliDry)
        XCTAssertEqual(cliDry.exit, 0)
        XCTAssertEqual(cliDry.result["dryRun"] as? Bool, true)

        let mcpDry = try await Self.offMain {
            try session.mcp.call("slots_set", arguments: ["pool": 1, "dryRun": true])
        }
        assertEnvelope(mcpDry)
        try await assertMatchesSchema(mcpDry, command: "slots set", cli: session.cli)
        XCTAssertEqual(mcpDry.exit, cliDry.exit)
        XCTAssertEqual(mcpDry.result["dryRun"] as? Bool, true)
        XCTAssertEqual((mcpDry.result["plan"] as? [String: Any])?["pool"] as? Int, 1)
        let afterDry = try await session.cli.run(["slots"])
        XCTAssertEqual((afterDry.result["plan"] as? [String: Any])?["generation"] as? Int, generation, "dry-run wrote nothing")

        let cliWrite = try await session.cli.run(["slots", "set", "--pool", "1", "--vm", "qa-1", "--if-generation", "\(generation)"])
        XCTAssertEqual(cliWrite.exit, 0, cliWrite.stdoutText)
        let next = generation + 1

        let stale = try await Self.offMain {
            try session.mcp.call("slots_switch", arguments: ["from": "qa-1", "to": "pool", "ifGeneration": generation])
        }
        assertEnvelope(stale)
        try await assertMatchesSchema(stale, command: "slots switch", cli: session.cli)
        XCTAssertEqual(stale.exit, 1)
        XCTAssertEqual(stale.code, "generationConflict")
        XCTAssertEqual(stale.error?["generation"] as? Int, next)
        XCTAssertTrue(stale.isError)
        let unchanged = try await session.cli.run(["slots"])
        XCTAssertEqual((unchanged.result["plan"] as? [String: Any])?["generation"] as? Int, next)

        let matched = try await Self.offMain {
            try session.mcp.call("slots_set", arguments: ["pool": 2, "ifGeneration": next])
        }
        assertEnvelope(matched)
        try await assertMatchesSchema(matched, command: "slots set", cli: session.cli)
        XCTAssertEqual(matched.exit, 0, matched.text)
        XCTAssertEqual((matched.result["plan"] as? [String: Any])?["generation"] as? Int, next + 1)
        XCTAssertEqual((matched.result["plan"] as? [String: Any])?["pool"] as? Int, 2)
    }

    func testLocalCommandsWorkThroughMCPWhileNoAppIsRunning() async throws {
        let mcp = try await offlineMCP()
        for name in ["schema", "version", "help"] {
            let reply = try await Self.offMain { try mcp.call(name) }
            assertEnvelope(reply)
            XCTAssertEqual(reply.exit, 0, name)
            XCTAssertTrue(reply.ok, name)
            XCTAssertFalse(reply.isError, name)
        }
        let schema = try await Self.offMain { try mcp.call("schema") }
        let commands = try XCTUnwrap(schema.result["commands"] as? [[String: Any]])
        XCTAssertTrue(commands.contains { ($0["words"] as? [String]) == ["mcp", "serve"] }, "schema describes mcp serve")
    }

    func testSocketBackedToolsReturnNotRunningExit69WhenOffline() async throws {
        let mcp = try await offlineMCP()
        let reply = try await Self.offMain { try mcp.call("status") }
        assertEnvelope(reply)
        XCTAssertEqual(reply.exit, 69)
        XCTAssertEqual(reply.code, "not-running")
        XCTAssertEqual(reply.envelope["ok"] as? Bool, false)
        XCTAssertTrue(reply.isError)
        XCTAssertNotNil(reply.raw["structuredContent"], "exit 69 is structured content")
        let binary = try CLIBinaryHarness.requireBinary()
        let schemaCLI = CLIBinaryHarness(binary: binary, socketPath: nil)
        try await assertMatchesSchema(reply, command: "status", cli: schemaCLI, socketPath: .some(nil))
    }

    func testToolsAreAnnotatedReadOnlyWriteOrDestructiveMatchingTheCommandTable() async throws {
        let session = try await started()
        let schema = try await session.cli.run(["schema"])
        let commands = try XCTUnwrap(schema.result["commands"] as? [[String: Any]])
        let tools = try await Self.offMain { try session.mcp.listTools() }
        let byName = Dictionary(uniqueKeysWithValues: tools.compactMap { tool -> (String, [String: Any])? in
            guard let name = tool["name"] as? String else {
                return nil
            }
            return (name, tool)
        })

        for command in commands where command["cliOnly"] as? Bool != true {
            let name = (command["words"] as? [String])?.joined(separator: " ") ?? ""
            let tool = try XCTUnwrap(byName[MCPTools.name(for: name)], name)
            let annotations = try XCTUnwrap(tool["annotations"] as? [String: Any], name)
            let writes = command["writes"] as? Bool ?? false
            let destructive = command["destructive"] as? Bool ?? false
            if !writes {
                XCTAssertEqual(annotations["readOnlyHint"] as? Bool, true, name)
                XCTAssertEqual(annotations["destructiveHint"] as? Bool, false, name)
            } else if destructive {
                XCTAssertEqual(annotations["readOnlyHint"] as? Bool, false, name)
                XCTAssertEqual(annotations["destructiveHint"] as? Bool, true, name)
            } else {
                XCTAssertEqual(annotations["readOnlyHint"] as? Bool, false, name)
                XCTAssertEqual(annotations["destructiveHint"] as? Bool, false, name)
            }
        }
        XCTAssertEqual(byName["status"]?["annotations"].flatMap { ($0 as? [String: Any])?["readOnlyHint"] as? Bool }, true)
        XCTAssertEqual(byName["slots_set"]?["annotations"].flatMap { ($0 as? [String: Any])?["readOnlyHint"] as? Bool }, false)
        XCTAssertEqual(byName["vm_stop"]?["annotations"].flatMap { ($0 as? [String: Any])?["destructiveHint"] as? Bool }, true)
        XCTAssertEqual(byName["pool_stop"]?["annotations"].flatMap { ($0 as? [String: Any])?["destructiveHint"] as? Bool }, true)
        XCTAssertEqual(byName["pool_drain"]?["annotations"].flatMap { ($0 as? [String: Any])?["destructiveHint"] as? Bool }, true)
        XCTAssertEqual(byName["vm_remove"]?["annotations"].flatMap { ($0 as? [String: Any])?["destructiveHint"] as? Bool }, true)
        XCTAssertEqual(byName["auth_clear"]?["annotations"].flatMap { ($0 as? [String: Any])?["destructiveHint"] as? Bool }, true)
    }

    func testSecretValuesNeverAppearInToolResultsOrErrors() async throws {
        let session = try await started()
        session.rig.world.ssh[.linux]?.username = "runner"
        session.rig.world.ssh[.linux]?.password = "pa55-never-printed"
        session.rig.world.gitHub.appId = "424242"
        session.rig.world.gitHub.privateKey = Data("-----BEGIN KEY never printed-----".utf8)

        let status = try await Self.offMain { try session.mcp.call("status") }
        assertEnvelope(status)
        XCTAssertEqual(status.exit, 0)
        let settings = try await Self.offMain { try session.mcp.call("settings_get") }
        assertEnvelope(settings)
        XCTAssertEqual(settings.exit, 0)

        let refused = try await Self.offMain {
            try session.mcp.call("settings_set", arguments: ["arguments": ["gitHub.privateKey", "-----BEGIN KEY never printed-----"]])
        }
        assertEnvelope(refused)

        for secret in ["pa55-never-printed", "424242", "never printed"] {
            XCTAssertFalse(status.text.contains(secret), "status tool printed a secret")
            XCTAssertFalse(status.envelopeText.contains(secret), "status envelope printed a secret")
            XCTAssertFalse(settings.text.contains(secret), "settings get printed a secret")
            XCTAssertFalse(refused.text.contains(secret), "settings set error printed a secret")
            XCTAssertFalse(refused.envelopeText.contains(secret), "settings set envelope printed a secret")
        }
        let pools = try XCTUnwrap(status.result["pools"] as? [String: [String: Any]])
        XCTAssertEqual(pools["linux"]?["sshLogin"] as? String, "set")
        let gitHub = try XCTUnwrap(status.result["gitHub"] as? [String: Any])
        XCTAssertEqual(gitHub["appID"] as? String, "set")
        XCTAssertEqual(gitHub["privateKey"] as? String, "set")

        let auth = try await Self.offMain { try session.mcp.call("auth_status") }
        assertEnvelope(auth)
        XCTAssertEqual(auth.exit, 0)
        for secret in ["pa55-never-printed", "424242", "never printed"] {
            XCTAssertFalse(auth.text.contains(secret), "auth status tool printed a secret")
            XCTAssertFalse(auth.envelopeText.contains(secret), "auth status envelope printed a secret")
        }
    }

    func testAuthSetReadsEnvAndNeverPrintsTheSecret() async throws {
        let planted = "planted-mcp-secret-NEVER-PRINT"
        let binary = try CLIBinaryHarness.requireBinary()
        let rig = try await SlotRig()
        rig.startServer()
        self.rig = rig
        let mcp = MCPBinaryHarness(binary: binary, socketPath: rig.socket)
        mcp.extraEnvironment["TARTELET_MCP_AUTH_SECRET"] = planted
        try await Self.offMain { try mcp.start() }
        self.mcp = mcp

        let set = try await Self.offMain {
            try mcp.call("auth_set", arguments: ["credential": "linux.sshUsername", "env": "TARTELET_MCP_AUTH_SECRET"])
        }
        assertEnvelope(set)
        XCTAssertEqual(set.exit, 0)
        XCTAssertFalse(set.text.contains(planted), "auth set tool printed a secret")
        XCTAssertFalse(set.envelopeText.contains(planted), "auth set envelope printed a secret")

        let status = try await Self.offMain { try mcp.call("auth_status") }
        assertEnvelope(status)
        XCTAssertEqual(status.exit, 0)
        XCTAssertFalse(status.text.contains(planted), "auth status tool printed a secret")
        let credentials = try XCTUnwrap(status.result["credentials"] as? [String: [String: Any]])
        XCTAssertEqual(credentials["linux.sshUsername"]?["state"] as? String, "set")
    }

    func testSchemaAndHelpDescribeMCPServe() async throws {
        let binary = try CLIBinaryHarness.requireBinary()
        let cli = CLIBinaryHarness(binary: binary, socketPath: nil)
        let schema = try await cli.run(["schema"], socketPath: .some(nil))
        CLIEnvelope.assertValid(schema)
        let commands = try XCTUnwrap(schema.result["commands"] as? [[String: Any]])
        let mcp = try XCTUnwrap(commands.first { ($0["words"] as? [String]) == ["mcp", "serve"] })
        XCTAssertEqual(mcp["answeredLocally"] as? Bool, true)
        XCTAssertEqual(mcp["cliOnly"] as? Bool, true)
        XCTAssertEqual(mcp["writes"] as? Bool, false)
        XCTAssertFalse((mcp["summary"] as? String ?? "").isEmpty)
        XCTAssertNotNil(mcp["resultSchema"] as? [String: Any])

        let help = try await cli.run(["help"], socketPath: .some(nil))
        CLIEnvelope.assertValid(help)
        let text = try XCTUnwrap(help.result["text"] as? String)
        XCTAssertTrue(text.contains("mcp serve"), text)
        let names = (help.result["commands"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }
        XCTAssertTrue(names.contains("mcp serve"))

        let one = try await cli.run(["help", "mcp", "serve"], socketPath: .some(nil))
        CLIEnvelope.assertValid(one)
        XCTAssertTrue((one.result["text"] as? String ?? "").contains("mcp serve"))
    }

    private func assertEnvelope(_ call: MCPBinaryHarness.ToolCall, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertFalse(call.envelope.isEmpty, "tool result carries the CLI JSON envelope: \(call.text)", file: file, line: line)
        XCTAssertNotNil(call.envelope["ok"] as? Bool, file: file, line: line)
        XCTAssertNotNil(call.envelope["exit"] as? Int, file: file, line: line)
        XCTAssertTrue(call.envelope.keys.contains("app"), file: file, line: line)
        XCTAssertEqual(call.exit, Int32(call.envelope["exit"] as? Int ?? -1), file: file, line: line)
        if call.ok {
            XCTAssertNotNil(call.envelope["result"], file: file, line: line)
            XCTAssertNil(call.envelope["error"], file: file, line: line)
        } else {
            XCTAssertNotNil(call.error?["code"] as? String, file: file, line: line)
            XCTAssertNotNil(call.error?["message"] as? String, file: file, line: line)
        }
        XCTAssertNotNil(call.raw["structuredContent"], "envelope is structured content", file: file, line: line)
    }

    private func assertMatchesSchema(
        _ call: MCPBinaryHarness.ToolCall, command name: String, cli: CLIBinaryHarness,
        socketPath: String?? = nil, file: StaticString = #filePath, line: UInt = #line
    ) async throws {
        let schema = try await cli.run(["schema"], socketPath: socketPath)
        let envelope = try XCTUnwrap(schema.result["envelope"] as? [String: Any], file: file, line: line)
        ControlJSONSchemaCheck.assertValid(call.envelope, schema: envelope, file: file, line: line)
        let commands = try XCTUnwrap(schema.result["commands"] as? [[String: Any]], file: file, line: line)
        let command = try XCTUnwrap(
            commands.first { ($0["words"] as? [String])?.joined(separator: " ") == name }, name, file: file, line: line
        )
        if call.ok {
            let resultSchema = try XCTUnwrap(command["resultSchema"] as? [String: Any], name, file: file, line: line)
            ControlJSONSchemaCheck.assertValid(call.envelope["result"] as Any, schema: resultSchema, file: file, line: line)
        } else {
            let errorSchema = try XCTUnwrap(command["errorSchema"] as? [String: Any], name, file: file, line: line)
            ControlJSONSchemaCheck.assertValid(call.envelope["error"] as Any, schema: errorSchema, file: file, line: line)
        }
    }

    private func prepareWorld(_ rig: SlotRig) async throws {
        rig.world.settings[pool: .macOS, \.virtualMachine] = .virtualMachine("mac-template")
        rig.world.settings[pool: .linux, \.virtualMachine] = .virtualMachine("linux-template")
        try rig.report(applied: 0, running: 0)
    }

    private func prepareSlots(_ rig: SlotRig, _ cli: CLIBinaryHarness) async throws {
        try await prepareWorld(rig)
        for arguments in [
            ["slots", "role", "add", "qa-1", "--macos"],
            ["slots", "role", "add", "ci-mac"],
            ["slots", "preset", "save", "two-runners", "--pool", "2"],
            ["slots", "use", "two-runners"]
        ] {
            let reply = try await cli.run(arguments)
            CLIEnvelope.assertValid(reply)
            XCTAssertEqual(reply.exit, 0, arguments.joined(separator: " "))
        }
    }

    /// The control server answers on the main actor, as the app does, so the MCP subprocess wait runs off it.
    private static func offMain<T>(_ work: @escaping () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global().async {
                do {
                    continuation.resume(returning: try work())
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }
}

private enum MCPOpsTools {
    static func assertListed(_ listed: [String], file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertFalse(listed.contains("events"), "events streams NDJSON and stays CLI-only", file: file, line: line)
        XCTAssertTrue(listed.contains("logs_export"), file: file, line: line)
        XCTAssertTrue(listed.contains("history_import"), file: file, line: line)
        XCTAssertTrue(listed.contains("allocation_check"), file: file, line: line)
        XCTAssertTrue(listed.contains("allocation_apply"), file: file, line: line)
        XCTAssertTrue(listed.contains("ssh-config"), file: file, line: line)
        XCTAssertTrue(listed.contains("vm_prune"), file: file, line: line)
        XCTAssertTrue(listed.contains("vm_copy-file"), file: file, line: line)
        XCTAssertTrue(listed.contains("audit"), file: file, line: line)
        XCTAssertTrue(listed.contains("tasks"), file: file, line: line)
        XCTAssertTrue(listed.contains("tasks_status"), file: file, line: line)
        XCTAssertTrue(listed.contains("slots_role_restart"), file: file, line: line)
        XCTAssertTrue(listed.contains("hooks_list"), file: file, line: line)
        XCTAssertTrue(listed.contains("hooks_set"), file: file, line: line)
        XCTAssertTrue(listed.contains("hooks_remove"), file: file, line: line)
        XCTAssertTrue(listed.contains("hooks_test"), file: file, line: line)
        XCTAssertTrue(listed.contains("analytics_steps"), file: file, line: line)
        XCTAssertTrue(listed.contains("analytics_tests"), file: file, line: line)
    }

    static func assertInputSchemas(_ byName: [String: [String: Any]], file: StaticString = #filePath, line: UInt = #line) throws {
        let logsExport = try XCTUnwrap(byName["logs_export"]?["inputSchema"] as? [String: Any], file: file, line: line)
        let logProperties = try XCTUnwrap(logsExport["properties"] as? [String: Any], file: file, line: line)
        XCTAssertEqual((logProperties["output"] as? [String: Any])?["type"] as? String, "string", file: file, line: line)
        XCTAssertEqual((logProperties["bundle"] as? [String: Any])?["type"] as? String, "boolean", file: file, line: line)
        let allocationApply = try XCTUnwrap(byName["allocation_apply"]?["inputSchema"] as? [String: Any], file: file, line: line)
        let applyProperties = try XCTUnwrap(allocationApply["properties"] as? [String: Any], file: file, line: line)
        XCTAssertEqual((applyProperties["dryRun"] as? [String: Any])?["type"] as? String, "boolean", file: file, line: line)
    }
}

extension MCPCLIBinaryHarnessTests {
    func testSettingsSetRefusesAMismatchedTemplateOverMCP() async throws {
        let session = try await started()
        let refused = try await Self.offMain {
            try session.mcp.call("settings_set", arguments: ["arguments": ["linux.template", "base"]])
        }
        assertEnvelope(refused)
        XCTAssertTrue(refused.isError)
        XCTAssertEqual(refused.code, "refused")
        XCTAssertTrue(refused.text.contains("macOS"))
    }
}
