import ControlData
import ControlProtocol
import Darwin
import Foundation
import GitHubDomain
import HistoryDomain
import VirtualMachineData
import VirtualMachineDomain
import XCTest

/// The shipped `tartelet` binary, as a subprocess, against a control server on `TARTELET_CONTROL_SOCKET`.
@MainActor
final class CLIBinaryHarnessTests: XCTestCase {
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
        rig.startServer()
        self.rig = rig
        let harness = CLIBinaryHarness(binary: binary, socketPath: rig.socket)
        self.harness = harness
        return (rig, harness)
    }

    fileprivate func run(
        _ harness: CLIBinaryHarness, _ arguments: [String], file: StaticString = #filePath, line: UInt = #line
    ) async throws -> CLIBinaryHarness.Reply {
        let reply = try await harness.run(arguments)
        CLIEnvelope.assertValid(reply, file: file, line: line)
        return reply
    }

    func testHelpMatrixMatchesMainOffline() async throws {
        let socket = testDirectory.appending(path: "missing.sock").path
        let current = CLIBinaryHarness(binary: try CLIBinaryHarness.requireBinary(), socketPath: socket)
        let main = ProcessInfo.processInfo.environment["TARTELET_MAIN_CLI"].map { path in
            CLIBinaryHarness(binary: URL(fileURLWithPath: path), socketPath: socket)
        }
        let cases = CLIHelpMatrix.cases()
        var changed: [String] = []
        for (arguments, expectation) in cases.sorted(by: { $0.key.lexicographicallyPrecedes($1.key) }) {
            let label = arguments.map { $0.contains(" ") ? "\"\($0)\"" : $0 }.joined(separator: " ")
            let reply = try await current.run(arguments)
            let baseline = try await main?.run(arguments)
            if let baseline {
                XCTAssertEqual(baseline.exit, expectation == .forwarded ? 69 : 0, "main: \(label)")
                if reply.exit != baseline.exit || reply.stdout != baseline.stdout || reply.stderrData != baseline.stderrData {
                    changed.append(label)
                }
            }
            if expectation == .usage {
                XCTAssertEqual(reply.exit, 2, label)
                XCTAssertEqual(reply.code, "usage", label)
                XCTAssertNil(reply.json["result"], label)
                continue
            }
            XCTAssertEqual(reply.exit, expectation == .forwarded ? 69 : 0, label)
            if let baseline {
                XCTAssertEqual(reply.stderrData, baseline.stderrData, label)
                XCTAssertEqual(reply.stdout, baseline.stdout, label)
            } else if expectation == .forwarded {
                XCTAssertEqual(reply.code, "not-running", label)
            } else if arguments == ["--version"] {
                let version = try await current.run(["version"])
                XCTAssertEqual(reply.stdout, version.stdout, label)
                XCTAssertEqual(reply.stderrData, version.stderrData, label)
            } else {
                XCTAssertTrue(reply.stderrData.isEmpty, label)
                XCTAssertEqual(reply.stdout, CLIHelpMatrix.mainHelp(arguments), label)
                XCTAssertEqual((reply.result["commands"] as? [Any])?.count, ControlCommands.all.count, label)
            }
        }
        print("Help matrix: \(cases.count) cases")
        if main != nil {
            print("Changed from main (\(changed.count)): \(changed.joined(separator: ", "))")
        }
    }

    func testUnknownHelpTopicIsAUsageErrorOffline() async throws {
        let harness = CLIBinaryHarness(binary: try CLIBinaryHarness.requireBinary(), socketPath: nil)
        let unknown = [["bogus"], ["vm", "bogus"], ["--version", "bogus"]]
        let topics = (unknown + [["status", "bogus"]]).map { ["help"] + $0 }
        let flagged = unknown.flatMap { [$0 + ["--help"], $0 + ["-h"]] }
        for arguments in topics + flagged {
            let reply = try await run(harness, arguments)
            XCTAssertEqual(reply.exit, 2, arguments.joined(separator: " "))
            XCTAssertEqual(reply.code, "usage")
            XCTAssertFalse(reply.json.keys.contains("result"))
        }
    }

    func testFailedDaemonStartReportsItsStartupDiagnostic() async throws {
        let binary = try CLIBinaryHarness.requireBinary()
        let app = testDirectory.appending(path: "FailedStart.app")
        defer { try? FileManager.default.removeItem(at: app) }
        let helper = app.appending(path: "Contents/Helpers/tartelet")
        let daemon = app.appending(path: "Contents/MacOS/Tartelet")
        for executable in [helper, daemon] {
            try FileManager.default.createDirectory(at: executable.deletingLastPathComponent(), withIntermediateDirectories: true)
        }
        try FileManager.default.copyItem(at: binary, to: helper)
        try Data("#!/bin/sh\nprintf '\\377startup diagnostic\\n' >&2\nexit 1\n".utf8).write(to: daemon)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: daemon.path)
        let harness = CLIBinaryHarness(binary: helper, socketPath: testDirectory.appending(path: "failed.sock").path)
        let reply = try await run(harness, ["daemon", "start"])
        XCTAssertEqual(reply.exit, 1)
        XCTAssertEqual(reply.code, "launchFailed")
        let message = try XCTUnwrap(reply.error?["message"] as? String)
        XCTAssertTrue(message.contains("startup diagnostic"), message)
    }

    func testSchemaSucceedsOfflineWhenNoAppIsRunningAndWhenTheSocketIsUnset() async throws {
        let binary = try CLIBinaryHarness.requireBinary()
        let missing = "/tmp/tt-cli-missing-\(UUID().uuidString.prefix(8)).sock"
        let withMissing = CLIBinaryHarness(binary: binary, socketPath: missing)
        let absent = try await withMissing.run(["schema"])
        CLIEnvelope.assertValid(absent)
        XCTAssertEqual(absent.exit, 0)
        XCTAssertEqual(absent.json["ok"] as? Bool, true)

        let unset = CLIBinaryHarness(binary: binary, socketPath: nil)
        let offline = try await unset.run(["schema"], socketPath: .some(nil))
        CLIEnvelope.assertValid(offline)
        XCTAssertEqual(offline.exit, 0)
        XCTAssertEqual(offline.json["ok"] as? Bool, true)
    }

    func testSchemaOutputIsByteIdenticalAcrossRuns() async throws {
        let binary = try CLIBinaryHarness.requireBinary()
        let harness = CLIBinaryHarness(binary: binary, socketPath: nil)
        let first = try await harness.run(["schema"], socketPath: .some(nil))
        let second = try await harness.run(["schema"], socketPath: .some(nil))
        CLIEnvelope.assertValid(first)
        CLIEnvelope.assertValid(second)
        XCTAssertEqual(first.stdout, second.stdout, "schema JSON is stable across runs")
        XCTAssertEqual(first.exit, 0)
    }

    func testSchemaListsEveryCommandWithMachineReadableContractsAndTheExitTable() async throws {
        let binary = try CLIBinaryHarness.requireBinary()
        let reply = try await CLIBinaryHarness(binary: binary).run(["schema"], socketPath: .some(nil))
        CLIEnvelope.assertValid(reply)
        XCTAssertEqual(reply.exit, 0)

        let commands = try XCTUnwrap(reply.result["commands"] as? [[String: Any]])
        let names = Set(commands.compactMap { ($0["words"] as? [String])?.joined(separator: " ") })
        XCTAssertEqual(names, CLIBinaryHarnessCatalog.listedCommands, "schema lists every existing command and no extras")

        let byName = Dictionary(uniqueKeysWithValues: commands.compactMap { command -> (String, [String: Any])? in
            guard let name = (command["words"] as? [String])?.joined(separator: " ") else {
                return nil
            }
            return (name, command)
        })
        XCTAssertEqual(byName["vm start"]?["arguments"] as? [String], ["NAME"])
        XCTAssertEqual(byName["vm stop"]?["arguments"] as? [String], ["NAME"])
        let setFlags = (byName["slots set"]?["flags"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }
        XCTAssertEqual(Set(setFlags), ["--pool", "--vm", "--dry-run", "--wait", "--if-generation"])
        let setErrors = (byName["slots set"]?["errors"] as? [[String: Any]] ?? [])
        XCTAssertTrue(
            setErrors.contains { $0["code"] as? String == "generationConflict" && $0["exit"] as? Int == 1 },
            "slots set documents the generation conflict"
        )
        let setErrorSchema = try XCTUnwrap(byName["slots set"]?["errorSchema"] as? [String: Any])
        let errorProperties = try XCTUnwrap(setErrorSchema["properties"] as? [String: Any])
        XCTAssertNotNil(errorProperties["generation"], "conflict errors carry the current generation")

        for command in commands {
            try CLISchemaContracts.assertListed(command)
        }

        let exits = try XCTUnwrap(reply.result["exits"] as? [[String: Any]])
        let codes = Set(exits.compactMap { $0["code"] as? Int })
        for code in [0, 1, 2, 3, 69, 70, 75, 77] {
            XCTAssertTrue(codes.contains(code), "exit table lists \(code)")
        }
        for exit in exits {
            XCTAssertNotNil(exit["code"] as? Int)
            XCTAssertFalse((exit["meaning"] as? String ?? "").isEmpty)
        }
        XCTAssertNotNil(reply.result["envelope"] as? [String: Any], "schema documents the reply envelope")
        XCTAssertNotNil(reply.result["hookReport"] as? [String: Any], "schema documents the hook report format")
    }

    func testEveryExistingCommandAnswersWithOneEnvelopeWhoseExitMatchesTheProcess() async throws {
        let (rig, harness) = try await started()
        try await prepareWorld(rig)

        for arguments in CLIBinaryHarnessCatalog.envelopeScenarios {
            _ = try await run(harness, arguments)
        }

        rig.stopServer()
        for arguments in CLIBinaryHarnessCatalog.closedAppScenarios {
            let reply = try await harness.run(arguments)
            CLIEnvelope.assertValid(reply)
            XCTAssertEqual(reply.exit, 69, arguments.joined(separator: " "))
        }
    }

    func testDocumentedExitCodesEachHaveARealisticScenario() async throws {
        let (rig, harness) = try await started()
        try await prepareWorld(rig)

        let success = try await run(harness, ["status"])
        XCTAssertEqual(success.exit, 0)

        rig.world.manualAdmission.refusal = [.memoryPressure(.critical)]
        try await rig.world.manualMachines.addLauncher(.example("example-vm"))
        rig.world.launcher.add(.example("example-vm"))
        let refused = try await run(harness, ["vm", "start", "example-vm"])
        XCTAssertEqual(refused.exit, 1)
        XCTAssertEqual(refused.code, "capacity")
        rig.world.manualAdmission.refusal = nil

        let usage = try await run(harness, ["status", "--verbose"])
        XCTAssertEqual(usage.exit, 2)
        XCTAssertEqual(usage.code, "usage")

        try await rig.standardSetup()
        let pending = try await run(harness, ["slots", "use", "runner-plus-qa", "--wait", "1"])
        XCTAssertEqual(pending.exit, 3)
        XCTAssertEqual(pending.code, "stillPending")

        rig.stopServer()
        let missing = try await harness.run(["status"])
        CLIEnvelope.assertValid(missing)
        XCTAssertEqual(missing.exit, 69)
        XCTAssertEqual(missing.code, "not-running")
        rig.startServer()

        try Data("not-json".utf8).write(to: rig.world.slotsFolder.appending(path: FileSlotStore.planFile))
        let internalError = try await run(harness, ["slots"])
        XCTAssertEqual(internalError.exit, 70)
        XCTAssertEqual(internalError.code, "storeUnreadable")
        try FileManager.default.removeItem(at: rig.world.slotsFolder.appending(path: FileSlotStore.planFile))

        let silent = CLIHarnessServer(answerLimit: .seconds(30)) { _ in
            try? await Task.sleep(for: .seconds(5))
            return Data()
        }
        silent.start()
        defer { silent.stop() }
        var timed = CLIBinaryHarness(binary: harness.binary, socketPath: silent.path, timeout: 10)
        timed.extraEnvironment["TARTELET_CONTROL_TIMEOUT"] = "1"
        let timeout = try await timed.run(["status"])
        CLIEnvelope.assertValid(timeout)
        XCTAssertEqual(timeout.exit, 75)
        XCTAssertEqual(timeout.code, "timed-out")

        XCTAssertEqual(chmod(rig.socket, 0), 0)
        defer { chmod(rig.socket, 0o600) }
        let forbidden = try await harness.run(["status"])
        CLIEnvelope.assertValid(forbidden)
        XCTAssertEqual(forbidden.exit, 77)
        XCTAssertEqual(forbidden.code, "forbidden")
    }

    func testRealRepliesMatchTheSchemasEveryCommandReports() async throws {
        let (rig, harness) = try await started()
        try await prepareWorld(rig)
        try await rig.standardSetup()

        let schemaReply = try await run(harness, ["schema"])
        let commands = try XCTUnwrap(schemaReply.result["commands"] as? [[String: Any]])
        let envelope = try XCTUnwrap(schemaReply.result["envelope"] as? [String: Any])
        let byName = Dictionary(uniqueKeysWithValues: commands.compactMap { command -> (String, [String: Any])? in
            guard let name = (command["words"] as? [String])?.joined(separator: " ") else {
                return nil
            }
            return (name, command)
        })

        var sawSuccess: Set<String> = []
        var sawError: Set<String> = []

        func check(_ arguments: [String], command name: String, file: StaticString = #filePath, line: UInt = #line) async throws {
            let reply = try await run(harness, arguments, file: file, line: line)
            ControlJSONSchemaCheck.assertValid(reply.json, schema: envelope, file: file, line: line)
            let command = try XCTUnwrap(byName[name], name, file: file, line: line)
            if reply.ok {
                sawSuccess.insert(name)
                let schema = try XCTUnwrap(command["resultSchema"] as? [String: Any], name, file: file, line: line)
                let result = try XCTUnwrap(reply.json["result"], "\(name) success has result", file: file, line: line)
                ControlJSONSchemaCheck.assertValid(result, schema: schema, file: file, line: line)
            } else {
                sawError.insert(name)
                let schema = try XCTUnwrap(command["errorSchema"] as? [String: Any], name, file: file, line: line)
                let error = try XCTUnwrap(reply.json["error"], "\(name) error has error", file: file, line: line)
                ControlJSONSchemaCheck.assertValid(error, schema: schema, file: file, line: line)
            }
        }

        for (arguments, name) in CLIBinaryHarnessCatalog.schemaScenarios {
            try await check(arguments, command: name)
        }

        try await CLIGuestSchema.check(rig, check: check)

        let completion = try await harness.run(["completion", "zsh"])
        XCTAssertEqual(completion.exit, 0)
        XCTAssertTrue(completion.stdoutText.contains("tartelet"))
        sawSuccess.insert("completion")
        try await check(["help", "bogus"], command: "help")
        try await check(["completion", "powershell"], command: "completion")
        try await check(["images", "list"], command: "images list")
        try await check(["images", "list", "--nope"], command: "images list")
        try await check(["logs", "export"], command: "logs export")
        try await check(["logs", "export", "--nope"], command: "logs export")
        try await check(["allocation", "check"], command: "allocation check")
        try await check(["allocation", "check", "--nope"], command: "allocation check")
        try await check(["allocation", "apply", "--dry-run"], command: "allocation apply")
        try await check(["allocation", "apply", "--nope"], command: "allocation apply")
        try await checkTaskCommands(self, harness: harness, byName: byName, envelope: envelope, sawSuccess: &sawSuccess, sawError: &sawError)
        try await CLIAnalyticsSchema.check(rig, check: check)
        try await CLIAnalyticsSchema.checkReport(harness, envelope: envelope, byName: byName, sawSuccess: &sawSuccess)
        try await check(["analytics", "report"], command: "analytics report")

        let authSet = try await harness.run(["auth", "set", "linux.sshUsername", "--stdin"], stdin: Data("runner\n".utf8))
        CLIEnvelope.assertValid(authSet)
        ControlJSONSchemaCheck.assertValid(authSet.json, schema: envelope)
        if authSet.ok {
            sawSuccess.insert("auth set")
            let schema = try XCTUnwrap(byName["auth set"]?["resultSchema"] as? [String: Any])
            ControlJSONSchemaCheck.assertValid(try XCTUnwrap(authSet.json["result"]), schema: schema)
        }
        try await check(["auth", "set", "linux.sshUsername"], command: "auth set")
        try await check(["mcp", "serve", "--nope"], command: "mcp serve")

        let imported = try await harness.run(["history", "import"])
        CLIEnvelope.assertValid(imported)
        sawError.insert("history import")
        ControlJSONSchemaCheck.assertValid(imported.json["error"] as Any, schema: try XCTUnwrap(byName["history import"]?["errorSchema"] as? [String: Any]))
        rig.world.historyClient.tokenError = nil
        try await check(["history", "import"], command: "history import")

        let streamed = try await harness.run(["events", "--duration", "0"])
        XCTAssertEqual(streamed.exit, 0, streamed.stdoutText)
        sawSuccess.insert("events")
        let eventSchema = try XCTUnwrap(byName["events"]?["resultSchema"] as? [String: Any])
        for line in streamed.lines {
            ControlJSONSchemaCheck.assertValid(line, schema: eventSchema)
        }
        let badEvents = try await harness.run(["events", "--last", "nope"])
        CLIEnvelope.assertValid(badEvents)
        sawError.insert("events")
        ControlJSONSchemaCheck.assertValid(badEvents.json["error"] as Any, schema: try XCTUnwrap(byName["events"]?["errorSchema"] as? [String: Any]))

        XCTAssertEqual(
            sawSuccess, CLIBinaryHarnessCatalog.listedCommands.subtracting(["daemon start", "daemon stop", "mcp serve"]),
            "every command except the daemon lifecycle and mcp serve produced a success reply against this server"
        )
        XCTAssertEqual(
            sawError, CLIBinaryHarnessCatalog.listedCommands,
            "every command produced an error reply"
        )

        try await checkGenerationConflict(harness, byName: byName, envelope: envelope, sawError: &sawError)
    }

    /// Templates so capacity can admit, a stopped persistent copy, a launcher role VM, and a pool report.
    private func prepareWorld(_ rig: SlotRig) async throws {
        rig.world.configurePoolsReady()
        rig.world.settings[pool: .macOS, \.virtualMachine] = .virtualMachine("mac-template")
        rig.world.settings[pool: .linux, \.virtualMachine] = .virtualMachine("linux-template")
        rig.world.host.libraries[rig.world.selectedLibrary, default: [:]]["desk"] = .stopped
        rig.world.host.ipAddresses["ci-mac"] = "192.168.64.21"
        rig.world.host.otherGuests = [
            RunningGuest(
                vmDirectory: "process 1", spec: GuestSpec(os: .other, cpuCount: 2, memoryBytes: 4 << 30), displayName: "Desk"
            )
        ]
        try rig.report(applied: 0, running: 0)
    }

    private func checkGenerationConflict(
        _ harness: CLIBinaryHarness,
        byName: [String: [String: Any]],
        envelope: [String: Any],
        sawError: inout Set<String>
    ) async throws {
        let current = try await run(harness, ["slots"])
        let generation = try XCTUnwrap((current.result["plan"] as? [String: Any])?["generation"] as? Int)
        let stale = ["slots", "set", "--pool", "1", "--if-generation", String(generation + 9)]
        let refused = try await run(harness, stale)
        sawError.insert("slots set")
        ControlJSONSchemaCheck.assertValid(refused.json, schema: envelope)
        ControlJSONSchemaCheck.assertValid(
            try XCTUnwrap(refused.json["error"]), schema: try XCTUnwrap(byName["slots set"]?["errorSchema"] as? [String: Any])
        )
        XCTAssertEqual(refused.exit, 1)
        XCTAssertEqual(refused.code, "generationConflict")
        XCTAssertEqual(refused.error?["generation"] as? Int, generation)
    }
}

@MainActor
private func checkTaskCommands(
    _ tests: CLIBinaryHarnessTests,
    harness: CLIBinaryHarness,
    byName: [String: [String: Any]],
    envelope: [String: Any],
    sawSuccess: inout Set<String>,
    sawError: inout Set<String>
) async throws {
    func check(_ arguments: [String], command name: String) async throws {
        let reply = try await tests.run(harness, arguments)
        ControlJSONSchemaCheck.assertValid(reply.json, schema: envelope)
        let command = try XCTUnwrap(byName[name], name)
        if reply.ok {
            sawSuccess.insert(name)
            ControlJSONSchemaCheck.assertValid(
                try XCTUnwrap(reply.json["result"]), schema: try XCTUnwrap(command["resultSchema"] as? [String: Any])
            )
        } else {
            sawError.insert(name)
            ControlJSONSchemaCheck.assertValid(
                try XCTUnwrap(reply.json["error"]), schema: try XCTUnwrap(command["errorSchema"] as? [String: Any])
            )
        }
    }

    try await check(["tasks"], command: "tasks")
    try await check(["tasks", "--nope"], command: "tasks")
    try await check(["tasks", "--all"], command: "tasks")
    try await check(["tasks", "status", "no-such-operation"], command: "tasks status")
    let listed = try await tests.run(harness, ["tasks", "--all"])
    let id = (listed.result["operations"] as? [[String: Any]])?.compactMap { $0["id"] as? String }.first
    try await check(["tasks", "status", try XCTUnwrap(id, "a slots write reports an operation id")], command: "tasks status")
}

/// Running-guest commands so `vm exec`, `vm copy-file`, `vm ip` and `vm wait` can succeed against their schemas.
@MainActor
private enum CLIGuestSchema {
    static func check(
        _ rig: SlotRig,
        check: ([String], String, StaticString, UInt) async throws -> Void
    ) async throws {
        rig.world.host.libraries[rig.world.selectedLibrary, default: [:]]["ci-mac"] = .running
        rig.world.host.running.append(ManualMachineID(library: rig.world.selectedLibrary, name: "ci-mac"))
        rig.world.host.ipAddresses["ci-mac"] = "192.168.64.21"
        try await check(["vm", "exec", "ci-mac", "--", "/usr/bin/true"], "vm exec", #filePath, #line)
        try await check(["vm", "exec", "no-such-vm", "--", "/usr/bin/true"], "vm exec", #filePath, #line)
        let copySource = testDirectory.appending(path: "tt-schema-copy-\(UUID().uuidString.prefix(8)).txt")
        try Data("schema-copy".utf8).write(to: copySource)
        defer { try? FileManager.default.removeItem(at: copySource) }
        try await check(
            ["vm", "copy-file", "ci-mac", "--to-guest", copySource.path, "/tmp/schema-copy.txt"], "vm copy-file", #filePath, #line
        )
        try await check(["vm", "copy-file", "ci-mac"], "vm copy-file", #filePath, #line)
        try await check(["vm", "ip", "ci-mac"], "vm ip", #filePath, #line)
        try await check(["vm", "ip", "no-such-vm"], "vm ip", #filePath, #line)
        try await check(["vm", "wait", "ci-mac", "--timeout", "1"], "vm wait", #filePath, #line)
        try await check(["vm", "wait", "no-such-vm", "--timeout", "1"], "vm wait", #filePath, #line)
    }
}

/// Seeds a stored job and one sample so `analytics job` can succeed against its schema.
@MainActor
private enum CLIAnalyticsSchema {
    static func check(
        _ rig: SlotRig,
        check: ([String], String, StaticString, UInt) async throws -> Void
    ) async throws {
        try await check(["analytics", "host"], "analytics host", #filePath, #line)
        try await check(["analytics", "host", "--since", "nope"], "analytics host", #filePath, #line)
        try await check(["analytics", "job", "999999"], "analytics job", #filePath, #line)
        rig.world.historyClient.tokenError = nil
        let analyticsNow = Date()
        rig.world.historyClient.jobs = [
            GitHubWorkflowJob(
                id: 76, runID: 76, runAttempt: 1, workflowName: "CI", status: "completed", conclusion: "success",
                createdAt: analyticsNow.addingTimeInterval(-60), startedAt: analyticsNow.addingTimeInterval(-50),
                completedAt: analyticsNow.addingTimeInterval(-5), labels: ["tartelet"], runnerName: "mac-template-1"
            )
        ]
        try await check(["history", "import"], "history import", #filePath, #line)
        await rig.world.telemetry.load()
        rig.world.telemetry.record(JobTelemetrySample(
            date: analyticsNow, host: "Example Mac", pool: .macOS, runner: "mac-template-1", jobID: 76,
            cpuPercent: 18, memoryUsedBytes: 1 << 30, vcpus: 3, memoryBytes: 4 << 30
        ))
        try await check(["analytics", "job", "76"], "analytics job", #filePath, #line)
        try await check(["analytics", "steps"], "analytics steps", #filePath, #line)
        try await check(["analytics", "steps", "--since", "nope"], "analytics steps", #filePath, #line)
        try await check(["analytics", "tests"], "analytics tests", #filePath, #line)
        try await check(["analytics", "tests", "--since", "nope"], "analytics tests", #filePath, #line)
        try await check(["analytics", "cache"], "analytics cache", #filePath, #line)
        try await check(["analytics", "cache", "--since", "nope"], "analytics cache", #filePath, #line)
        try await check(["analytics", "selective"], "analytics selective", #filePath, #line)
        try await check(["analytics", "selective", "--nope"], "analytics selective", #filePath, #line)
        try await check(["analytics", "snapshot"], "analytics snapshot", #filePath, #line)
        try await check(["analytics", "snapshot", "--nope"], "analytics snapshot", #filePath, #line)
        try await check(["analytics", "fleet"], "analytics fleet", #filePath, #line)
        try await check(["analytics", "fleet", "--group-by", "planet"], "analytics fleet", #filePath, #line)
        try await check(["analytics", "diagnose"], "analytics diagnose", #filePath, #line)
        try await check(["analytics", "diagnose", "--since", "nope"], "analytics diagnose", #filePath, #line)
        try await check(["analytics", "autotune", "status"], "analytics autotune status", #filePath, #line)
        try await check(["analytics", "autotune", "status", "--nope"], "analytics autotune status", #filePath, #line)
        try await check(["analytics", "autotune", "enable", "--nope"], "analytics autotune enable", #filePath, #line)
        try await check(["analytics", "autotune", "disable", "--nope"], "analytics autotune disable", #filePath, #line)
        try await check(["analytics", "autotune", "run"], "analytics autotune run", #filePath, #line)
        try await check(["analytics", "autotune", "run", "--dry-run"], "analytics autotune run", #filePath, #line)
        try await check(["analytics", "autotune", "enable"], "analytics autotune enable", #filePath, #line)
        try await check(["analytics", "autotune", "disable"], "analytics autotune disable", #filePath, #line)
        rig.world.historyClient.tokenError = GitHubJobHistoryError.permissionNotGranted
    }

    static func checkReport(
        _ harness: CLIBinaryHarness,
        envelope: [String: Any],
        byName: [String: [String: Any]],
        sawSuccess: inout Set<String>
    ) async throws {
        _ = try await harness.run(["settings", "set", "analytics.hooks.repositories", "example-org/app"])
        let reported = try await harness.run(
            ["analytics", "report"],
            stdin: Data(
                (
                    #"{"kind":"cache","repository":"example-org/app","jobID":76,"key":"k","result":"hit","#
                        + #""sizeBytes":1,"restoreSeconds":1,"saveSeconds":0,"persistent":false}"#
                ).utf8
            )
        )
        CLIEnvelope.assertValid(reported)
        ControlJSONSchemaCheck.assertValid(reported.json, schema: envelope)
        XCTAssertEqual(reported.exit, 0, reported.stdoutText)
        if reported.ok {
            sawSuccess.insert("analytics report")
            let schema = try XCTUnwrap(byName["analytics report"]?["resultSchema"] as? [String: Any])
            ControlJSONSchemaCheck.assertValid(try XCTUnwrap(reported.json["result"]), schema: schema)
        }
    }
}

private enum CLISchemaContracts {
    static func assertListed(_ command: [String: Any], file: StaticString = #filePath, line: UInt = #line) throws {
        let name = (command["words"] as? [String])?.joined(separator: " ") ?? "?"
        if command["writes"] as? Bool == true, name.hasPrefix("slots") {
            let flags = (command["flags"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }
            XCTAssertTrue(flags.contains("--if-generation"), "\(name) takes --if-generation", file: file, line: line)
            let errors = command["errors"] as? [[String: Any]] ?? []
            XCTAssertTrue(
                errors.contains { $0["code"] as? String == "generationConflict" && $0["exit"] as? Int == 1 },
                "\(name) documents the generation conflict",
                file: file, line: line
            )
        }
        XCTAssertNotNil(command["words"] as? [String], name, file: file, line: line)
        XCTAssertNotNil(command["arguments"] as? [String], name, file: file, line: line)
        XCTAssertNotNil(command["flags"] as? [[String: Any]], name, file: file, line: line)
        let resultSchema = try XCTUnwrap(
            command["resultSchema"] as? [String: Any], "\(name) has a result schema", file: file, line: line
        )
        if name == "completion" {
            XCTAssertEqual(resultSchema["type"] as? String, "string", name, file: file, line: line)
        } else {
            XCTAssertEqual(resultSchema["type"] as? String, "object", name, file: file, line: line)
        }
        XCTAssertFalse(
            (resultSchema["description"] as? String ?? "").contains("No result schema is documented"),
            "\(name) has a complete result schema",
            file: file, line: line
        )
        if name == "mcp serve" {
            XCTAssertEqual(command["cliOnly"] as? Bool, true, file: file, line: line)
            XCTAssertTrue(
                (resultSchema["description"] as? String ?? "").contains("does not return the CLI envelope"),
                "mcp serve documents that it has no CLI envelope",
                file: file, line: line
            )
        }
        if name == "completion" {
            XCTAssertEqual(command["cliOnly"] as? Bool, true, file: file, line: line)
            XCTAssertTrue(
                (resultSchema["description"] as? String ?? "").contains("not a JSON envelope"),
                "completion documents that success is the script, not a JSON envelope",
                file: file, line: line
            )
        }
        if name == "events" {
            XCTAssertEqual(command["streaming"] as? Bool, true, file: file, line: line)
            XCTAssertEqual(command["cliOnly"] as? Bool, true, file: file, line: line)
        }
        if [
            "logs export", "history import", "allocation check", "allocation apply",
            "tasks", "tasks status",
            "analytics job", "analytics host", "analytics steps", "analytics tests",
            "analytics report", "analytics cache", "analytics selective",
            "analytics snapshot", "analytics fleet", "analytics diagnose", "analytics autotune status",
            "analytics autotune enable", "analytics autotune disable", "analytics autotune run", "audit",
            "hooks list", "hooks set", "hooks remove", "hooks test", "vm copy-file"
        ].contains(name) {
            XCTAssertEqual(command["cliOnly"] as? Bool, false, name, file: file, line: line)
            XCTAssertEqual(command["streaming"] as? Bool, false, name, file: file, line: line)
            XCTAssertEqual(
                resultSchema["additionalProperties"] as? Bool, false, "\(name) result schema is closed", file: file, line: line
            )
        }
        let errorSchema = try XCTUnwrap(
            command["errorSchema"] as? [String: Any], "\(name) has an error schema", file: file, line: line
        )
        XCTAssertEqual(errorSchema["type"] as? String, "object", name, file: file, line: line)
        XCTAssertNotNil(command["errors"] as? [[String: Any]], name, file: file, line: line)
    }
}

private enum CLIBinaryHarnessCatalog {
    static let envelopeScenarios: [[String]] = [
        ["status"],
        ["pool", "start"],
        ["pool", "drain"],
        ["pool", "stop"],
        ["capacity"],
        ["vm", "list"],
        ["vm", "start", "ci-mac"],
        ["vm", "exec", "ci-mac", "--", "/usr/bin/true"],
        ["vm", "copy-file", "ci-mac", "--to-guest", "/tmp/a", "/tmp/b"],
        ["vm", "ip", "ci-mac"],
        ["vm", "wait", "ci-mac", "--timeout", "1"],
        ["vm", "stop", "ci-mac"],
        ["vm", "add", "desk"],
        ["vm", "copy", "base", "--as", "cli-copy"],
        ["vm", "launcher", "qa-1"],
        ["vm", "protect", "ci-mac"],
        ["vm", "remove", "desk"],
        ["vm", "prune"],
        ["history"],
        ["version"],
        ["schema"],
        ["help"],
        ["help", "status"],
        ["completion", "powershell"],
        ["slots"],
        ["slots", "roles"],
        ["slots", "role", "add", "qa-1", "--macos"],
        ["slots", "preset", "list"],
        ["slots", "preset", "save", "two-runners", "--pool", "2"],
        ["slots", "set", "--pool", "2"],
        ["slots", "switch", "pool", "off"],
        ["slots", "drain", "--seats", "0"],
        ["slots", "use", "two-runners"],
        ["slots", "cancel"],
        ["slots", "preset", "remove", "two-runners"],
        ["slots", "role", "remove", "qa-1"],
        ["settings", "get"],
        ["settings", "set", "cpuOvercommit", "2"],
        ["images", "list"],
        ["auth", "status"],
        ["auth", "clear", "linux.sshPassword"],
        ["ssh-config", "--print"],
        ["daemon", "start"],
        ["daemon", "stop"],
        ["logs", "export"],
        ["history", "import"],
        ["allocation", "check"],
        ["allocation", "apply", "--dry-run"],
        ["tasks"],
        ["tasks", "--all"],
        ["tasks", "status", "no-such-operation"],
        ["analytics", "job", "1"],
        ["analytics", "host"],
        ["analytics", "steps"],
        ["analytics", "tests"],
        ["analytics", "cache"],
        ["analytics", "selective"],
        ["analytics", "report"],
        ["analytics", "snapshot"],
        ["analytics", "fleet"],
        ["audit"],
        ["hooks", "list"],
        ["hooks", "set", "poolStarted", "true"],
        ["hooks", "test", "poolStarted"],
        ["hooks", "remove", "poolStarted"],
        ["not-a-command"],
        ["status", "--verbose"]
    ]

    static let closedAppScenarios: [[String]] = [
        ["status"], ["capacity"], ["vm", "list"], ["history"], ["slots"], ["vm", "start", "ci-mac"],
        ["vm", "ip", "ci-mac"], ["vm", "wait", "ci-mac"], ["vm", "exec", "ci-mac", "--", "/usr/bin/true"],
        ["vm", "copy-file", "ci-mac", "--to-guest", "/tmp/a", "/tmp/b"],
        ["vm", "add", "desk"], ["vm", "copy", "base", "--as", "cli-copy"], ["vm", "remove", "desk"],
        ["vm", "protect", "ci-mac"], ["vm", "launcher", "qa-1"], ["vm", "prune"],
        ["pool", "start"], ["settings", "get"], ["settings", "set", "cpuOvercommit", "2"], ["images", "list"],
        ["auth", "status"], ["auth", "clear", "gitHub.appID"],
        ["ssh-config", "--print"], ["daemon", "stop"],
        ["logs", "export"], ["history", "import"], ["allocation", "check"], ["allocation", "apply"],
        ["tasks"], ["tasks", "--all"], ["tasks", "status", "no-such-operation"],
        ["analytics", "job", "1"], ["analytics", "host"],
        ["analytics", "steps"], ["analytics", "tests"],
        ["analytics", "cache"], ["analytics", "selective"], ["analytics", "report"],
        ["analytics", "snapshot"], ["analytics", "fleet"],
        ["events", "--duration", "0"], ["audit"],
        ["hooks", "list"], ["hooks", "set", "poolStarted", "true"], ["hooks", "remove", "poolStarted"],
        ["hooks", "test", "poolStarted"]
    ]

    static let schemaScenarios: [([String], String)] = [
        (["status"], "status"),
        (["status", "--verbose"], "status"),
        (["pool", "start"], "pool start"),
        (["pool", "start", "--verbose"], "pool start"),
        (["pool", "drain"], "pool drain"),
        (["pool", "drain", "--wait", "soon"], "pool drain"),
        (["pool", "stop"], "pool stop"),
        (["pool", "stop", "--nope"], "pool stop"),
        (["capacity"], "capacity"),
        (["capacity", "--linux", "99"], "capacity"),
        (["vm", "list"], "vm list"),
        (["vm", "list", "--nope"], "vm list"),
        (["vm", "start", "ci-mac"], "vm start"),
        (["vm", "start", "no-such-vm"], "vm start"),
        (["vm", "stop", "ci-mac"], "vm stop"),
        (["vm", "stop", "no-such-vm"], "vm stop"),
        (["vm", "ip", "ci-mac"], "vm ip"),
        (["vm", "ip", "ci-mac", "--wait", "soon"], "vm ip"),
        (["vm", "wait", "ci-mac", "--timeout", "0"], "vm wait"),
        (["vm", "wait", "ci-mac", "--timeout", "soon"], "vm wait"),
        (["vm", "add", "desk"], "vm add"),
        (["vm", "add", "no-such-machine"], "vm add"),
        (["vm", "copy", "base", "--as", "schema-copy"], "vm copy"),
        (["vm", "copy", "base"], "vm copy"),
        (["vm", "launcher", "qa-1"], "vm launcher"),
        (["vm", "launcher", "ci-mac"], "vm launcher"),
        (["vm", "protect", "linux-1"], "vm protect"),
        (["vm", "protect", "no-such"], "vm protect"),
        (["vm", "remove", "desk"], "vm remove"),
        (["vm", "remove", "no-such"], "vm remove"),
        (["vm", "prune"], "vm prune"),
        (["vm", "prune", "--nope"], "vm prune"),
        (["history"], "history"),
        (["history", "--nope"], "history"),
        (["version"], "version"),
        (["version", "--nope"], "version"),
        (["schema"], "schema"),
        (["schema", "--nope"], "schema"),
        (["help"], "help"),
        (["help", "status"], "help"),
        (["slots"], "slots"),
        (["slots", "--nope"], "slots"),
        (["slots", "roles"], "slots roles"),
        (["slots", "roles", "--nope"], "slots roles"),
        (["slots", "role", "add", "linux-1"], "slots role add"),
        (["slots", "role", "add", "qa-1", "--macos"], "slots role add"),
        (["slots", "role", "remove", "no-such"], "slots role remove"),
        (["slots", "role", "restart", "qa-1", "--on"], "slots role restart"),
        (["slots", "role", "restart", "no-such", "--on"], "slots role restart"),
        (["slots", "set", "--pool", "2"], "slots set"),
        (["slots", "set"], "slots set"),
        (["slots", "switch", "pool", "off"], "slots switch"),
        (["slots", "switch", "pool", "pool"], "slots switch"),
        (["slots", "drain"], "slots drain"),
        (["slots", "drain", "--seats", "99"], "slots drain"),
        (["slots", "use", "two-runners"], "slots use"),
        (["slots", "use", "missing-preset"], "slots use"),
        (["slots", "cancel"], "slots cancel"),
        (["slots", "cancel", "--nope"], "slots cancel"),
        (["slots", "preset", "list"], "slots preset list"),
        (["slots", "preset", "list", "--nope"], "slots preset list"),
        (["slots", "preset", "save", "again", "--pool", "1"], "slots preset save"),
        (["slots", "preset", "save", "bad name"], "slots preset save"),
        (["slots", "preset", "remove", "again"], "slots preset remove"),
        (["slots", "preset", "remove", "missing"], "slots preset remove"),
        (["slots", "role", "remove", "qa-1"], "slots role remove"),
        (["settings", "get"], "settings get"),
        (["settings", "get", "no-such-key"], "settings get"),
        (["settings", "set", "linux.count", "1"], "settings set"),
        (["settings", "set", "linux.count", "99"], "settings set"),
        (["auth", "status"], "auth status"),
        (["auth", "status", "--nope"], "auth status"),
        (["auth", "clear", "linux.sshUsername"], "auth clear"),
        (["auth", "clear", "no-such-credential"], "auth clear"),
        (["daemon", "start"], "daemon start"),
        (["daemon", "start", "--nope"], "daemon start"),
        (["daemon", "stop"], "daemon stop"),
        (["daemon", "stop", "--nope"], "daemon stop"),
        (["mcp", "serve", "--nope"], "mcp serve"),
        (["ssh-config"], "ssh-config"),
        (["ssh-config", "--print", "--install"], "ssh-config"),
        (["audit"], "audit"),
        (["audit", "--since", "not-a-time"], "audit"),
        (["hooks", "list"], "hooks list"),
        (["hooks", "list", "--nope"], "hooks list"),
        (["hooks", "set", "poolStarted", "true"], "hooks set"),
        (["hooks", "set", "notAnEvent", "true"], "hooks set"),
        (["hooks", "test", "poolStarted"], "hooks test"),
        (["hooks", "list"], "hooks list"),
        (["hooks", "remove", "poolStarted"], "hooks remove"),
        (["hooks", "remove", "notAnEvent"], "hooks remove"),
        (["hooks", "test", "poolStopped"], "hooks test")
    ]

    static let listedCommands: Set<String> = [
        "status", "pool start", "pool stop", "pool drain", "capacity", "vm list", "vm start", "vm stop", "history", "version", "schema", "help",
        "completion",
        "vm exec", "vm copy-file", "vm ip", "vm wait", "vm add", "vm copy", "vm remove", "vm protect", "vm launcher", "vm prune", "images list",
        "slots", "slots roles", "slots role add", "slots role remove", "slots role restart", "slots set", "slots switch", "slots drain",
        "slots use", "slots cancel", "slots preset list", "slots preset save", "slots preset remove",
        "settings get", "settings set",
        "auth status", "auth set", "auth clear",
        "daemon start", "daemon stop",
        "mcp serve",
        "ssh-config",
        "events", "logs export", "history import", "allocation check", "allocation apply",
        "tasks", "tasks status",
        "analytics job", "analytics host", "analytics steps", "analytics tests",
        "analytics report", "analytics cache", "analytics selective",
        "analytics snapshot", "analytics fleet", "analytics diagnose",
        "analytics autotune status", "analytics autotune enable", "analytics autotune disable", "analytics autotune run",
        "audit",
        "hooks list", "hooks set", "hooks remove", "hooks test"
    ]
}
