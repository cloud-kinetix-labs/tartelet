import ControlData
import ControlProtocol
import Darwin
import Foundation
import VirtualMachineDomain
import XCTest

/// Control-write audit log through the shipped `tartelet` binary.
@MainActor
final class CLIBinaryHarnessAuditTests: XCTestCase {
    private var rig: SlotRig?
    private var harness: CLIBinaryHarness?
    private let planted = "planted-secret-AUDIT-64-never-record"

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
        rig.startServer()
        self.rig = rig
        let harness = CLIBinaryHarness(binary: binary, socketPath: rig.socket)
        self.harness = harness
        return (rig, harness)
    }

    private func run(
        _ harness: CLIBinaryHarness, _ arguments: [String], stdin: Data? = nil,
        file: StaticString = #filePath, line: UInt = #line
    ) async throws -> CLIBinaryHarness.Reply {
        let reply = try await harness.run(arguments, stdin: stdin)
        CLIEnvelope.assertValid(reply, file: file, line: line)
        return reply
    }

    private func entries(_ reply: CLIBinaryHarness.Reply) throws -> [[String: Any]] {
        try XCTUnwrap(reply.result["entries"] as? [[String: Any]], reply.stdoutText)
    }

    func testWritesIncludingRefusedOnesAreRecordedAndReadsAreNot() async throws {
        let (rig, harness) = try await started()
        try await prepareSlots(rig, harness)

        let before = try await run(harness, ["audit"])
        XCTAssertEqual(before.exit, 0, before.stdoutText)
        let baseline = try entries(before).count

        let status = try await run(harness, ["status"])
        XCTAssertEqual(status.exit, 0)
        let settingsGet = try await run(harness, ["settings", "get"])
        XCTAssertEqual(settingsGet.exit, 0)
        let slots = try await run(harness, ["slots"])
        XCTAssertEqual(slots.exit, 0)
        let authStatus = try await run(harness, ["auth", "status"])
        XCTAssertEqual(authStatus.exit, 0)
        let analytics = try await run(harness, ["analytics", "host"])
        XCTAssertEqual(analytics.exit, 0, analytics.stdoutText)
        for arguments in [
            ["analytics", "steps"], ["analytics", "tests"], ["tasks"], ["tasks", "--all"], ["hooks", "list"]
        ] {
            let reply = try await run(harness, arguments)
            XCTAssertEqual(reply.exit, 0, arguments.joined(separator: " ") + " " + reply.stdoutText)
        }

        let afterReads = try await run(harness, ["audit"])
        XCTAssertEqual(try entries(afterReads).count, baseline, "read-only commands are not recorded as writes")

        let generation = try XCTUnwrap((slots.result["plan"] as? [String: Any])?["generation"] as? Int)
        let set = try await run(harness, ["settings", "set", "cpuOvercommit", "2"])
        XCTAssertEqual(set.exit, 0, set.stdoutText)
        let slotsSet = try await run(harness, ["slots", "set", "--pool", "1", "--vm", "qa-1"])
        XCTAssertEqual(slotsSet.exit, 0, slotsSet.stdoutText)
        let afterGeneration = try XCTUnwrap((slotsSet.result["plan"] as? [String: Any])?["generation"] as? Int)
        XCTAssertEqual(afterGeneration, generation + 1)

        let refused = try await run(harness, ["pool", "start"])
        XCTAssertEqual(refused.exit, 1, refused.stdoutText)
        let authClear = try await run(harness, ["auth", "clear", "linux.sshPassword"])
        XCTAssertEqual(authClear.exit, 0, authClear.stdoutText)
        let vmProtect = try await run(harness, ["vm", "protect", "ci-mac", "on"])
        XCTAssertEqual(vmProtect.exit, 0, vmProtect.stdoutText)

        let audit = try await run(harness, ["audit"])
        XCTAssertEqual(audit.exit, 0, audit.stdoutText)
        let recorded = try entries(audit)
        XCTAssertGreaterThan(recorded.count, baseline)
        let writes = Array(recorded.suffix(from: baseline))
        XCTAssertEqual(writes.map { $0["command"] as? String }, [
            "settings set", "slots set", "pool start", "auth clear", "vm protect"
        ])
        XCTAssertEqual(writes.map { $0["outcome"] as? String }, ["ok", "ok", "refused", "ok", "ok"])
        XCTAssertEqual(writes[2]["errorCode"] as? String, refused.code)
        XCTAssertNil(writes[0]["errorCode"])
        for entry in writes {
            XCTAssertNotNil(entry["timestamp"] as? String)
            XCTAssertNotNil(entry["arguments"])
            let caller = try XCTUnwrap(entry["caller"] as? [String: Any], "\(entry)")
            XCTAssertNotNil(caller["name"] as? String)
            XCTAssertGreaterThan(caller["pid"] as? Int ?? 0, 0)
        }
        XCTAssertEqual(writes[1]["generationBefore"] as? Int, generation)
        XCTAssertEqual(writes[1]["generationAfter"] as? Int, afterGeneration)
        XCTAssertNil(writes[0]["generationBefore"])
        XCTAssertNil(writes[0]["generationAfter"])

        let commands = recorded.compactMap { $0["command"] as? String }
        for read in [
            "status", "settings get", "slots", "auth status", "analytics host", "analytics steps", "analytics tests",
            "tasks", "hooks list", "audit"
        ] {
            XCTAssertFalse(commands.contains(read), "\(read) must not appear as a write")
        }
        _ = rig
    }

    func testAuditLastSinceOrderAndBadValues() async throws {
        let (_, harness) = try await started()
        for value in ["1", "2", "3"] {
            let set = try await run(harness, ["settings", "set", "cpuOvercommit", value])
            XCTAssertEqual(set.exit, 0, set.stdoutText)
        }

        let all = try await run(harness, ["audit"])
        XCTAssertEqual(all.exit, 0, all.stdoutText)
        let recorded = try entries(all)
        XCTAssertGreaterThanOrEqual(recorded.count, 3)
        let stamps = recorded.compactMap { $0["timestamp"] as? String }
        XCTAssertEqual(stamps, stamps.sorted(), "entries are oldest first")

        let last = try await run(harness, ["audit", "--last", "2"])
        XCTAssertEqual(last.exit, 0, last.stdoutText)
        let lastEntries = try entries(last)
        XCTAssertEqual(lastEntries.count, 2)
        XCTAssertEqual(lastEntries.map { $0["timestamp"] as? String }, Array(stamps.suffix(2)))

        let firstStamp = try XCTUnwrap(stamps.first)
        let since = try await run(harness, ["audit", "--since", firstStamp])
        XCTAssertEqual(since.exit, 0, since.stdoutText)
        XCTAssertEqual(try entries(since).count, recorded.count)

        let future = try await run(harness, ["audit", "--since", "2099-01-01T00:00:00Z"])
        XCTAssertEqual(future.exit, 0, future.stdoutText)
        XCTAssertEqual(try entries(future).count, 0)

        for arguments in [
            ["audit", "--last", "-1"],
            ["audit", "--last", "nope"],
            ["audit", "--since", "not-a-time"],
            ["audit", "--since"],
            ["audit", "--nope"]
        ] {
            let bad = try await run(harness, arguments)
            XCTAssertEqual(bad.exit, 2, arguments.joined(separator: " "))
            XCTAssertEqual(bad.code, "usage", arguments.joined(separator: " "))
        }
    }

    func testEventsStreamAuditEntriesAsADocumentedType() async throws {
        let (_, harness) = try await started()
        let set = try await run(harness, ["settings", "set", "cpuOvercommit", "2"])
        XCTAssertEqual(set.exit, 0, set.stdoutText)

        let events = try await harness.run(["events", "--type", "audit", "--last", "20", "--duration", "0"])
        XCTAssertEqual(events.exit, 0, events.stdoutText)
        XCTAssertFalse(events.lines.isEmpty, events.stdoutText)
        for line in events.lines {
            XCTAssertEqual(line["type"] as? String, "audit")
            XCTAssertNotNil(line["seq"] as? Int)
            XCTAssertNotNil(line["timestamp"] as? String)
            let data = try XCTUnwrap(line["data"] as? [String: Any])
            XCTAssertEqual(data["command"] as? String, "settings set")
            XCTAssertEqual(data["outcome"] as? String, "ok")
            XCTAssertNil(line["ok"], "events stdout is NDJSON, not the envelope")
        }
    }

    func testPlantedSecretsNeverAppearInAuditEntriesOrEvents() async throws {
        let (rig, harness) = try await started()
        rig.world.ssh[.linux]?.password = planted
        rig.world.gitHub.privateKey = Data("-----BEGIN KEY \(planted)-----".utf8)

        let set = try await harness.run(
            ["auth", "set", "linux.sshPassword", "--stdin"], stdin: Data((planted + "\n").utf8)
        )
        CLIEnvelope.assertValid(set)
        XCTAssertEqual(set.exit, 0, set.stdoutText)
        XCTAssertFalse(set.stdoutText.contains(planted))

        let refused = try await harness.run(
            ["auth", "set", "linux.sshPassword", "--stdin"], stdin: Data((planted + "\n").utf8)
        )
        CLIEnvelope.assertValid(refused)

        let audit = try await run(harness, ["audit"])
        XCTAssertEqual(audit.exit, 0, audit.stdoutText)
        XCTAssertFalse(audit.stdoutText.contains(planted), "audit entries must not contain the planted secret")
        let recorded = try entries(audit)
        XCTAssertTrue(recorded.contains { $0["command"] as? String == "auth set" })
        let encoded = String(bytes: try JSONSerialization.data(withJSONObject: recorded), encoding: .utf8) ?? ""
        XCTAssertFalse(encoded.contains(planted))

        let events = try await harness.run(["events", "--type", "audit", "--last", "20", "--duration", "0"])
        XCTAssertEqual(events.exit, 0, events.stdoutText)
        XCTAssertFalse(events.stdoutText.contains(planted), "audit events must not contain the planted secret")
        XCTAssertFalse(rig.logs.text.contains(planted))
    }

    func testAuditRetentionBoundAndRestartSurvival() async throws {
        let binary = try CLIBinaryHarness.requireBinary()
        let ops = FileManager.default.temporaryDirectory.appending(path: "audit-restart-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: ops) }

        func serve(_ retention: Int) async throws -> ServedAudit {
            let world = World(opsFolder: ops, auditRetention: retention)
            world.configurePoolsReady()
            let socket = "/tmp/tt-aud-\(UUID().uuidString.prefix(8)).sock"
            let server = ControlServer(
                socketPath: socket, logger: SilentLogger(),
                stream: { request, write in await world.service.stream(request, write: write) },
                handle: { request in await world.service.handle(request) }
            )
            XCTAssertEqual(server.start(), .listening)
            return ServedAudit(
                world: world, server: server, harness: CLIBinaryHarness(binary: binary, socketPath: socket), socket: socket
            )
        }

        let served = try await serve(3)
        for value in ["2", "3", "4", "5", "6"] {
            let set = try await served.harness.run(["settings", "set", "linux.count", value])
            CLIEnvelope.assertValid(set)
            XCTAssertEqual(set.exit, 0, set.stdoutText)
        }
        let bounded = try await served.harness.run(["audit"])
        CLIEnvelope.assertValid(bounded)
        let kept = try XCTUnwrap(bounded.result["entries"] as? [[String: Any]])
        XCTAssertEqual(kept.count, 3, "the audit record keeps the documented maximum")
        XCTAssertEqual(kept.compactMap { ($0["arguments"] as? [String])?.last }, ["4", "5", "6"])
        XCTAssertEqual(bounded.result["retention"] as? Int, 3)

        served.server.stop()
        unlink(served.socket)

        let restarted = try await serve(3)
        defer {
            restarted.server.stop()
            unlink(restarted.socket)
        }
        let replay = try await restarted.harness.run(["audit"])
        CLIEnvelope.assertValid(replay)
        let survived = try XCTUnwrap(replay.result["entries"] as? [[String: Any]])
        XCTAssertEqual(survived.count, 3, "the audit record survives an app restart")
        XCTAssertEqual(survived.compactMap { ($0["arguments"] as? [String])?.last }, ["4", "5", "6"])
    }

    func testAuditExits69WhenTheAppIsClosedAndSchemaDescribesIt() async throws {
        let binary = try CLIBinaryHarness.requireBinary()
        let missing = CLIBinaryHarness(binary: binary, socketPath: "/tmp/tt-aud-missing-\(UUID().uuidString.prefix(8)).sock")
        let absent = try await missing.run(["audit"])
        CLIEnvelope.assertValid(absent)
        XCTAssertEqual(absent.exit, 69)

        let schema = try await CLIBinaryHarness(binary: binary).run(["schema"], socketPath: .some(nil))
        CLIEnvelope.assertValid(schema)
        let commands = try XCTUnwrap(schema.result["commands"] as? [[String: Any]])
        let byName = Dictionary(uniqueKeysWithValues: commands.compactMap { command -> (String, [String: Any])? in
            guard let name = (command["words"] as? [String])?.joined(separator: " ") else {
                return nil
            }
            return (name, command)
        })
        let audit = try XCTUnwrap(byName["audit"])
        XCTAssertEqual(audit["writes"] as? Bool, false)
        let flags = Set((audit["flags"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String })
        XCTAssertTrue(flags.isSuperset(of: ["--last", "--since"]))
        let details = (audit["details"] as? String ?? "") + (audit["summary"] as? String ?? "")
        XCTAssertTrue(details.contains("oldest"))
        XCTAssertTrue(details.localizedCaseInsensitiveContains("secret"))
        XCTAssertTrue(details.contains("\(ControlCommands.auditRetention)") || details.contains("maximum"))
        let resultSchema = try XCTUnwrap(audit["resultSchema"] as? [String: Any])
        let properties = try XCTUnwrap(resultSchema["properties"] as? [String: Any])
        XCTAssertNotNil(properties["entries"])
        XCTAssertNotNil(audit["errorSchema"] as? [String: Any])
        let events = try XCTUnwrap(byName["events"])
        let eventDetails = events["details"] as? String ?? ""
        XCTAssertTrue(eventDetails.contains("audit"), "events documents the audit event type")

        let (_, harness) = try await started()
        let success = try await run(harness, ["audit"])
        XCTAssertEqual(success.exit, 0, success.stdoutText)
        ControlJSONSchemaCheck.assertValid(success.json["result"] as Any, schema: resultSchema)
        let failure = try await run(harness, ["audit", "--since", "not-a-time"])
        XCTAssertEqual(failure.exit, 2)
        ControlJSONSchemaCheck.assertValid(
            failure.json["error"] as Any, schema: try XCTUnwrap(audit["errorSchema"] as? [String: Any])
        )
        let envelope = try XCTUnwrap(schema.result["envelope"] as? [String: Any])
        ControlJSONSchemaCheck.assertValid(success.json, schema: envelope)
        ControlJSONSchemaCheck.assertValid(failure.json, schema: envelope)
    }

    private func prepareSlots(_ rig: SlotRig, _ harness: CLIBinaryHarness) async throws {
        for argv in [
            ["slots", "role", "add", "qa-1", "--macos"],
            ["slots", "role", "add", "ci-mac"],
            ["slots", "set", "--pool", "2"]
        ] {
            let reply = try await run(harness, argv)
            XCTAssertEqual(reply.exit, 0, argv.joined(separator: " ") + " " + reply.stdoutText)
        }
        try rig.report(applied: 0, running: 0)
        _ = rig
    }
}

@MainActor
extension CLIBinaryHarnessAuditTests {
    func testNewWriteCommandsAreRecordedAndTheirReadsAreNot() async throws {
        let (rig, harness) = try await started()
        try await prepareSlots(rig, harness)
        rig.world.host.libraries[rig.world.selectedLibrary, default: [:]]["ci-mac"] = .running
        let id = ManualMachineID(library: rig.world.selectedLibrary, name: "ci-mac")
        if !rig.world.host.running.contains(id) {
            rig.world.host.running.append(id)
        }

        let before = try await run(harness, ["audit"])
        XCTAssertEqual(before.exit, 0, before.stdoutText)
        let baseline = try entries(before).count

        for arguments in [["tasks"], ["hooks", "list"], ["analytics", "steps"], ["analytics", "tests"]] {
            let reply = try await run(harness, arguments)
            XCTAssertEqual(reply.exit, 0, arguments.joined(separator: " ") + " " + reply.stdoutText)
        }
        let afterReads = try await run(harness, ["audit"])
        XCTAssertEqual(try entries(afterReads).count, baseline, "tasks, hooks list and analytics reads are not recorded")

        let prune = try await run(harness, ["vm", "prune", "--dry-run"])
        XCTAssertEqual(prune.exit, 0, prune.stdoutText)
        let restart = try await run(harness, ["slots", "role", "restart", "qa-1", "--on"])
        XCTAssertEqual(restart.exit, 0, restart.stdoutText)
        let hooksSet = try await run(harness, ["hooks", "set", "poolStarted", "true"])
        XCTAssertEqual(hooksSet.exit, 0, hooksSet.stdoutText)
        let hooksTest = try await run(harness, ["hooks", "test", "poolStarted"])
        XCTAssertEqual(hooksTest.exit, 0, hooksTest.stdoutText)
        let hooksRemove = try await run(harness, ["hooks", "remove", "poolStarted"])
        XCTAssertEqual(hooksRemove.exit, 0, hooksRemove.stdoutText)

        let scratch = FileManager.default.temporaryDirectory.appending(path: "tt-aud-copy-\(UUID().uuidString.prefix(8)).txt")
        try Data("audit-copy\n".utf8).write(to: scratch)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let copied = try await run(
            harness, ["vm", "copy-file", "ci-mac", "--to-guest", scratch.path, "/Users/admin/audit-copy.txt"]
        )
        XCTAssertEqual(copied.exit, 0, copied.stdoutText)

        let audit = try await run(harness, ["audit"])
        XCTAssertEqual(audit.exit, 0, audit.stdoutText)
        let writes = Array(try entries(audit).suffix(from: baseline))
        XCTAssertEqual(writes.map { $0["command"] as? String }, [
            "vm prune", "slots role restart", "hooks set", "hooks test", "hooks remove", "vm copy-file"
        ])
        XCTAssertEqual(writes.map { $0["outcome"] as? String }, ["ok", "ok", "ok", "ok", "ok", "ok"])
        _ = rig
    }

    func testCommandsThatCarryFreeTextAreRecordedWithoutThatText() async throws {
        let (rig, harness) = try await started()
        rig.world.host.libraries[rig.world.selectedLibrary, default: [:]]["ci-mac"] = .running
        let id = ManualMachineID(library: rig.world.selectedLibrary, name: "ci-mac")
        if !rig.world.host.running.contains(id) {
            rig.world.host.running.append(id)
        }
        let header = "Authorization: token \(planted)"

        let exec = try await run(
            harness, ["vm", "exec", "ci-mac", "--timeout", "9", "--", "curl", "-H", header, "https://example.test"]
        )
        XCTAssertEqual(exec.exit, 0, exec.stdoutText)
        XCTAssertEqual(rig.world.host.execCommands.last?.command.arguments.contains(header), true, "the guest still gets the full command")
        let hook = try await run(harness, ["hooks", "set", "poolStarted", "curl -H '\(header)' https://example.test"])
        XCTAssertEqual(hook.exit, 0, hook.stdoutText)
        let malformed = try await run(harness, ["vm", "exec", "ci-mac", "--no-such-flag", "--", "curl", "-H", header])
        XCTAssertEqual(malformed.exit, 2, malformed.stdoutText)
        let launcher = try await run(harness, ["vm", "launcher", "qa-1", "--start", "vm-launcher --auth \(planted) up", "--cpus", "4"])
        XCTAssertEqual(launcher.exit, 0, launcher.stdoutText)
        let noEvent = try await run(harness, ["hooks", "set", "curl -H '\(header)'"])
        XCTAssertEqual(noEvent.exit, 2, noEvent.stdoutText)

        let audit = try await run(harness, ["audit"])
        XCTAssertEqual(audit.exit, 0, audit.stdoutText)
        XCTAssertFalse(audit.stdoutText.contains(planted), "audit entries must not hold what a command said")
        let recorded = try entries(audit)
        func arguments(of command: String, outcome: String) throws -> [String] {
            let entry = try XCTUnwrap(
                recorded.last { $0["command"] as? String == command && $0["outcome"] as? String == outcome }, command
            )
            return try XCTUnwrap(entry["arguments"] as? [String])
        }
        XCTAssertEqual(try arguments(of: "vm exec", outcome: "ok"), ["ci-mac", "--timeout", "9", "--", "curl", "[not recorded]"])
        XCTAssertEqual(try arguments(of: "hooks set", outcome: "ok"), ["poolStarted", "[not recorded]"])
        XCTAssertEqual(try arguments(of: "vm exec", outcome: "refused"), ["ci-mac", "[not recorded]"], "a line that did not parse is cut the same way")
        XCTAssertEqual(try arguments(of: "vm launcher", outcome: "ok"), ["qa-1", "--start", "[not recorded]", "--cpus", "4"])
        XCTAssertEqual(try arguments(of: "hooks set", outcome: "refused"), ["[not recorded]"], "a command given where the event belongs is not kept")

        let events = try await harness.run(["events", "--type", "audit", "--last", "20", "--duration", "0"])
        XCTAssertEqual(events.exit, 0, events.stdoutText)
        XCTAssertFalse(events.stdoutText.contains(planted), "audit events must not hold what a command said")
        XCTAssertFalse(rig.logs.text.contains(planted))
    }

    func testReadOnlyRefusedWritesAreRecorded() async throws {
        let binary = try CLIBinaryHarness.requireBinary()
        let (rig, harness) = try await started()
        let granted = try await run(harness, ["settings", "set", "control.readOnlyUsers", "nobody"])
        XCTAssertEqual(granted.exit, 0, granted.stdoutText)

        rig.stopServer()
        let world = rig.world
        let suiteName = world.suiteName
        let nobody = getpwnam("nobody")!.pointee.pw_uid
        let server = ControlServer(
            socketPath: rig.socket, logger: rig.logs, peerUID: { _ in nobody },
            readOnlyAccess: { caller in
                ControlAccess.isGranted(caller, names: ControlAccess.savedNames(suiteName: suiteName))
            },
            sharesSocket: {
                !ControlAccess.names(in: ControlAccess.savedNames(suiteName: suiteName)).isEmpty
            },
            stream: { request, write in await world.service.stream(request, write: write) },
            handle: { request in await world.service.handle(request) }
        )
        XCTAssertEqual(server.start(), .listening)
        defer {
            server.stop()
            unlink(rig.socket)
        }

        let refused = try await run(harness, ["settings", "set", "cpuOvercommit", "2"])
        XCTAssertEqual(refused.exit, 77, refused.stdoutText)
        XCTAssertEqual(refused.code, "readOnly")
        for arguments in [
            ["vm", "prune", "--dry-run"],
            ["slots", "role", "restart", "qa-1", "--on"],
            ["hooks", "set", "poolStarted", "true"],
            ["hooks", "remove", "poolStarted"],
            ["hooks", "test", "poolStarted"],
            ["vm", "copy-file", "ci-mac", "--to-guest", "/tmp/a", "/tmp/b"],
            ["ssh-config", "--print"]
        ] {
            let write = try await run(harness, arguments)
            XCTAssertEqual(write.exit, 77, arguments.joined(separator: " ") + " " + write.stdoutText)
            XCTAssertEqual(write.code, "readOnly", arguments.joined(separator: " "))
        }
        for arguments in [["tasks"], ["hooks", "list"], ["audit"], ["analytics", "steps"], ["analytics", "tests"]] {
            let read = try await run(harness, arguments)
            XCTAssertEqual(read.exit, 0, arguments.joined(separator: " ") + " " + read.stdoutText)
        }

        server.stop()
        unlink(rig.socket)
        rig.startServer()
        let audit = try await run(harness, ["audit"])
        XCTAssertEqual(audit.exit, 0, audit.stdoutText)
        let recorded = try entries(audit)
        let refusedWrite = try XCTUnwrap(recorded.last { $0["command"] as? String == "settings set" && $0["outcome"] as? String == "refused" })
        XCTAssertEqual(refusedWrite["errorCode"] as? String, "readOnly")
        let caller = try XCTUnwrap(refusedWrite["caller"] as? [String: Any])
        XCTAssertEqual(caller["uid"] as? Int, Int(nobody))
        XCTAssertEqual(caller["name"] as? String, "tartelet")
        for command in [
            "vm prune", "slots role restart", "hooks set", "hooks remove", "hooks test", "vm copy-file", "ssh-config"
        ] {
            let entry = try XCTUnwrap(
                recorded.last { $0["command"] as? String == command && $0["outcome"] as? String == "refused" },
                command
            )
            XCTAssertEqual(entry["errorCode"] as? String, "readOnly", command)
        }
        let commands = recorded.compactMap { $0["command"] as? String }
        for read in ["tasks", "hooks list", "audit", "analytics steps", "analytics tests"] {
            XCTAssertFalse(commands.contains(read), "\(read) must not appear as a write")
        }
    }

}

private struct ServedAudit {
    var world: World
    var server: ControlServer
    var harness: CLIBinaryHarness
    var socket: String
}
