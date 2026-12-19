import ControlData
import ControlProtocol
import Darwin
import Foundation
import GitHubDomain
import VirtualMachineDomain
import XCTest

/// Observability and ops through the shipped `tartelet` binary.
@MainActor
final class CLIBinaryHarnessOpsTests: XCTestCase {
    private var rig: SlotRig?
    private var harness: CLIBinaryHarness?
    private let planted = "planted-secret-OPS-58-never-export"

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
        rig.world.configurePoolsReady()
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

    func testEventsStreamPoolLifecycleAsNDJSONAndHonourCountTypeAndDuration() async throws {
        let (rig, harness) = try await started()
        let started = try await run(harness, ["pool", "start"])
        XCTAssertEqual(started.exit, 0, started.stdoutText)
        try await waitUntil { rig.world.pools.isAnyStarted }

        let events = try await harness.run(["events", "--type", "poolStarted", "--last", "20", "--count", "1", "--duration", "2"])
        XCTAssertEqual(events.exit, 0, events.stdoutText)
        XCTAssertFalse(events.lines.isEmpty, events.stdoutText)
        for line in events.lines {
            XCTAssertEqual(line["type"] as? String, "poolStarted")
            XCTAssertNotNil(line["seq"] as? Int)
            XCTAssertNotNil(line["timestamp"] as? String)
            XCTAssertNotNil(line["data"] as? [String: Any])
            XCTAssertNil(line["ok"], "events stdout is NDJSON, not the envelope")
        }
        let seqs = events.lines.compactMap { $0["seq"] as? Int }
        XCTAssertEqual(seqs, seqs.sorted())
        XCTAssertEqual(Set(seqs).count, seqs.count)

        let drained = try await run(harness, ["pool", "drain"])
        XCTAssertEqual(drained.exit, 0, drained.stdoutText)
        let draining = try await harness.run(["events", "--type", "poolDraining", "--last", "5", "--duration", "0"])
        XCTAssertEqual(draining.exit, 0, draining.stdoutText)
        XCTAssertEqual(draining.lines.last?["type"] as? String, "poolDraining")

        let stopped = try await run(harness, ["pool", "stop"])
        XCTAssertEqual(stopped.exit, 0, stopped.stdoutText)
        let poolStopped = try await harness.run(["events", "--type", "poolStopped", "--last", "10", "--duration", "0"])
        XCTAssertEqual(poolStopped.exit, 0, poolStopped.stdoutText)
        XCTAssertFalse(poolStopped.lines.isEmpty, poolStopped.stdoutText)

        let timed = try await harness.run(["events", "--duration", "1"])
        XCTAssertEqual(timed.exit, 0, timed.stdoutText)
    }

    func testEventsFollowALivePoolStartWithoutGaps() async throws {
        let (rig, harness) = try await started()
        async let streamed = harness.run(["events", "--type", "poolStarted", "--count", "1", "--duration", "8"])
        try await Task.sleep(for: .milliseconds(500))
        let started = try await run(harness, ["pool", "start"])
        XCTAssertEqual(started.exit, 0, started.stdoutText)
        try await waitUntil { rig.world.pools.isAnyStarted }
        let events = try await streamed
        XCTAssertEqual(events.exit, 0, events.stdoutText)
        XCTAssertEqual(events.lines.first?["type"] as? String, "poolStarted", events.stdoutText)
    }

    func testEventsSinceLastTruncationRestartAndSecretRedaction() async throws {
        let binary = try CLIBinaryHarness.requireBinary()
        let ops = FileManager.default.temporaryDirectory.appending(path: "ops-restart-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: ops) }

        func serve(_ retention: Int) async throws -> ServedOps {
            let world = World(opsFolder: ops, eventRetention: retention)
            world.configurePoolsReady()
            world.ssh[.macOS]?.password = planted
            world.gitHub.privateKey = Data(planted.utf8)
            let socket = "/tmp/tt-ops-\(UUID().uuidString.prefix(8)).sock"
            let server = ControlServer(
                socketPath: socket, logger: SilentLogger(),
                stream: { request, write in await world.service.stream(request, write: write) },
                handle: { request in await world.service.handle(request) }
            )
            XCTAssertEqual(server.start(), .listening)
            return ServedOps(world: world, server: server, harness: CLIBinaryHarness(binary: binary, socketPath: socket), socket: socket)
        }

        let served = try await serve(3)
        let world = served.world
        let server = served.server
        let harness = served.harness
        let socket = served.socket
        _ = world
        for index in 1 ... 5 {
            world.service.emit("settingsChanged", data: ["n": String(index), "note": planted])
        }
        let last = try await harness.run(["events", "--last", "2", "--duration", "0"])
        XCTAssertEqual(last.exit, 0, last.stdoutText)
        XCTAssertEqual(last.lines.compactMap { $0["seq"] as? Int }, [4, 5])
        XCTAssertFalse(last.stdoutText.contains(planted), "replayed events must redact secrets")

        let since = try await harness.run(["events", "--since", "4", "--duration", "0"])
        XCTAssertEqual(since.lines.compactMap { $0["seq"] as? Int }, [5])

        let truncated = try await harness.run(["events", "--since", "0", "--duration", "0"])
        XCTAssertEqual(truncated.lines.first?["type"] as? String, "eventsTruncated")
        XCTAssertEqual(truncated.lines.first?["oldestSeq"] as? Int, 3)
        XCTAssertEqual(truncated.lines.dropFirst().compactMap { $0["seq"] as? Int }, [3, 4, 5])

        let negative = try await harness.run(["events", "--last", "-1"])
        CLIEnvelope.assertValid(negative)
        XCTAssertEqual(negative.exit, 2)
        let garbage = try await harness.run(["events", "--last", "nope"])
        CLIEnvelope.assertValid(garbage)
        XCTAssertEqual(garbage.exit, 2)

        server.stop()
        unlink(socket)

        let restartedServe = try await serve(3)
        let restartedWorld = restartedServe.world
        let restarted = restartedServe.server
        let again = restartedServe.harness
        let socket2 = restartedServe.socket
        defer {
            restarted.stop()
            unlink(socket2)
        }
        let replay = try await again.run(["events", "--last", "3", "--duration", "0"])
        XCTAssertEqual(replay.lines.compactMap { $0["seq"] as? Int }, [3, 4, 5], "retained events survive a restart")
        restartedWorld.service.emit("settingsChanged", data: ["n": "6"])
        let after = try await again.run(["events", "--since", "5", "--duration", "0"])
        let newSeqs = after.lines.compactMap { $0["seq"] as? Int }
        XCTAssertFalse(newSeqs.isEmpty)
        XCTAssertGreaterThan(newSeqs.min() ?? 0, 5, "sequence numbers are not reused across restarts")
        XCTAssertFalse(after.stdoutText.contains(planted))
    }

    func testLogsExportAndBundleRedactSecretsAndRefuseUnwritablePaths() async throws {
        let (rig, harness) = try await started()
        rig.world.ssh[.linux]?.password = planted
        rig.world.gitHub.privateKey = Data("-----BEGIN KEY \(planted)-----".utf8)
        try planted.write(
            to: rig.world.logsFolder.appending(path: "2026-12-19.txt"), atomically: true, encoding: .utf8
        )
        rig.world.service.emit("settingsChanged", data: ["note": planted])

        let stdout = try await run(harness, ["logs", "export"])
        XCTAssertEqual(stdout.exit, 0, stdout.stdoutText)
        XCTAssertEqual(stdout.result["destination"] as? String, "stdout")
        XCTAssertFalse((stdout.result["logs"] as? String ?? "").contains(planted))
        XCTAssertFalse(stdout.stdoutText.contains(planted))

        let file = FileManager.default.temporaryDirectory.appending(path: "tartelet-logs-\(UUID().uuidString).txt")
        defer { try? FileManager.default.removeItem(at: file) }
        let exported = try await run(harness, ["logs", "export", "--output", file.path])
        XCTAssertEqual(exported.exit, 0, exported.stdoutText)
        XCTAssertEqual(exported.result["path"] as? String, file.path)
        let written = try String(contentsOf: file, encoding: .utf8)
        XCTAssertFalse(written.contains(planted))

        let archive = FileManager.default.temporaryDirectory.appending(path: "tartelet-bundle-\(UUID().uuidString).zip")
        defer { try? FileManager.default.removeItem(at: archive) }
        let bundled = try await run(harness, ["logs", "export", "--bundle", "--output", archive.path])
        XCTAssertEqual(bundled.exit, 0, bundled.stdoutText)
        XCTAssertEqual(bundled.result["path"] as? String, archive.path)
        try OpsBundleCheck.assertRedacts(archive, secret: planted)

        let locked = FileManager.default.temporaryDirectory.appending(path: "tartelet-locked-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true)
        XCTAssertEqual(chmod(locked.path, 0o555), 0)
        defer {
            chmod(locked.path, 0o755)
            try? FileManager.default.removeItem(at: locked)
        }
        let refused = try await run(harness, ["logs", "export", "--bundle", "--output", locked.appending(path: "out.zip").path])
        XCTAssertEqual(refused.exit, 1, refused.stdoutText)
        XCTAssertEqual(refused.code, "unwritable")
        XCTAssertFalse(FileManager.default.fileExists(atPath: locked.appending(path: "out.zip").path))
        let leftovers = (try? FileManager.default.contentsOfDirectory(atPath: locked.path)) ?? []
        XCTAssertFalse(leftovers.contains { $0.hasSuffix(".zip") || $0.hasSuffix(".tmp") }, "\(leftovers)")
    }

    func testHistoryImportAddsJobsOnceAndReportsGitHubFailures() async throws {
        let (rig, harness) = try await started()
        let unauthorized = try await run(harness, ["history", "import"])
        XCTAssertEqual(unauthorized.exit, 1, unauthorized.stdoutText)
        XCTAssertEqual(unauthorized.code, "unauthorized")

        rig.world.historyClient.tokenError = nil
        rig.world.historyClient.unreachable = true
        let unreachable = try await run(harness, ["history", "import"])
        XCTAssertEqual(unreachable.exit, 1, unreachable.stdoutText)
        XCTAssertEqual(unreachable.code, "unreachable")

        rig.world.historyClient.unreachable = false
        let now = Date()
        rig.world.historyClient.jobs = [
            GitHubWorkflowJob(
                id: 11, runID: 7, runAttempt: 1, workflowName: "CI", status: "completed", conclusion: "success",
                createdAt: now.addingTimeInterval(-60), startedAt: now.addingTimeInterval(-50), completedAt: now.addingTimeInterval(-10),
                labels: ["tartelet"], runnerName: "mac-template-1"
            )
        ]
        let first = try await run(harness, ["history", "import"])
        XCTAssertEqual(first.exit, 0, first.stdoutText)
        XCTAssertEqual(first.result["added"] as? Int, 1)
        XCTAssertEqual(first.result["updated"] as? Int, 0)

        let second = try await run(harness, ["history", "import"])
        XCTAssertEqual(second.exit, 0, second.stdoutText)
        XCTAssertEqual(second.result["added"] as? Int, 0)
        XCTAssertEqual(second.result["jobs"] as? Int, first.result["jobs"] as? Int)

        let report = try await run(harness, ["history"])
        XCTAssertEqual(report.exit, 0)
        XCTAssertGreaterThan((report.result["pools"] as? [String: [String: Any]])?["macOS"]?["jobs"] as? Int ?? 0, 0)
    }

    func testAllocationApplyPersistsTheSuggestedMixAndDryRunSavesNothing() async throws {
        let (rig, harness) = try await started()
        rig.world.configurePoolsReady(linuxCount: 5)
        rig.world.seedAllocationHistory()
        XCTAssertEqual(rig.world.capacityHost.specs["mac-template"]?.cpuCount, 3)
        XCTAssertEqual(rig.world.capacityHost.specs["linux-template"]?.cpuCount, 2)

        let before = try await run(harness, ["settings", "get"])
        let beforeSettings = try XCTUnwrap(before.result["settings"] as? [String: Any])
        XCTAssertEqual(beforeSettings["macOS.count"] as? Int, 1)
        XCTAssertEqual(beforeSettings["linux.count"] as? Int, 5)

        let check = try await run(harness, ["allocation", "check"])
        XCTAssertEqual(check.exit, 0, check.stdoutText)
        let suggestion = try XCTUnwrap(check.result["suggestion"] as? [String: Any], check.stdoutText)
        let proposed = try XCTUnwrap(suggestion["proposed"] as? [String: Any])
        let proposedMac = try XCTUnwrap(proposed["macOS"] as? Int)
        let proposedLinux = try XCTUnwrap(proposed["linux"] as? Int)
        XCTAssertNotEqual([proposedMac, proposedLinux], [1, 5], "check recommends a different mix")
        XCTAssertEqual(check.result["reasons"] as? [String], [])

        let dry = try await run(harness, ["allocation", "apply", "--dry-run"])
        XCTAssertEqual(dry.exit, 0, dry.stdoutText)
        XCTAssertEqual(dry.result["dryRun"] as? Bool, true)
        XCTAssertEqual(dry.result["changed"] as? Bool, true)
        XCTAssertEqual(dry.result["saved"] as? Bool, false)
        XCTAssertEqual((dry.result["proposed"] as? [String: Any])?["macOS"] as? Int, proposedMac)
        XCTAssertEqual((dry.result["proposed"] as? [String: Any])?["linux"] as? Int, proposedLinux)
        let afterDry = try await run(harness, ["settings", "get"])
        let drySettings = try XCTUnwrap(afterDry.result["settings"] as? [String: Any])
        XCTAssertEqual(drySettings["macOS.count"] as? Int, 1)
        XCTAssertEqual(drySettings["linux.count"] as? Int, 5)

        let applied = try await run(harness, ["allocation", "apply"])
        XCTAssertEqual(applied.exit, 0, applied.stdoutText)
        XCTAssertEqual(applied.result["dryRun"] as? Bool, false)
        XCTAssertEqual(applied.result["changed"] as? Bool, true)
        XCTAssertEqual(applied.result["saved"] as? Bool, true)
        XCTAssertEqual((applied.result["proposed"] as? [String: Any])?["macOS"] as? Int, proposedMac)
        XCTAssertEqual((applied.result["proposed"] as? [String: Any])?["linux"] as? Int, proposedLinux)

        let saved = try await run(harness, ["settings", "get"])
        let savedSettings = try XCTUnwrap(saved.result["settings"] as? [String: Any])
        XCTAssertEqual(savedSettings["macOS.count"] as? Int, proposedMac)
        XCTAssertEqual(savedSettings["linux.count"] as? Int, proposedLinux)
        XCTAssertEqual(rig.world.settings[pool: .macOS, \.numberOfVirtualMachines], proposedMac)
        XCTAssertEqual(rig.world.settings[pool: .linux, \.numberOfVirtualMachines], proposedLinux)
    }

    func testAllocationCheckAndDryRunApplyChangeNothing() async throws {
        let (rig, harness) = try await started()
        rig.world.settings[pool: .macOS, \.virtualMachine] = .virtualMachine("mac-template")
        rig.world.settings[pool: .linux, \.virtualMachine] = .virtualMachine("linux-template")
        let beforeMac = rig.world.settings[pool: .macOS, \.numberOfVirtualMachines]
        let beforeLinux = rig.world.settings[pool: .linux, \.numberOfVirtualMachines]

        let check = try await run(harness, ["allocation", "check"])
        XCTAssertEqual(check.exit, 0, check.stdoutText)
        XCTAssertNotNil(check.result["current"] as? [String: Any])
        XCTAssertNotNil(check.result["reasons"] as? [String])
        XCTAssertEqual(rig.world.settings[pool: .macOS, \.numberOfVirtualMachines], beforeMac)
        XCTAssertEqual(rig.world.settings[pool: .linux, \.numberOfVirtualMachines], beforeLinux)

        let dry = try await run(harness, ["allocation", "apply", "--dry-run"])
        XCTAssertEqual(dry.exit, 0, dry.stdoutText)
        XCTAssertEqual(dry.result["dryRun"] as? Bool, true)
        XCTAssertEqual(dry.result["saved"] as? Bool, false)
        XCTAssertEqual(rig.world.settings[pool: .macOS, \.numberOfVirtualMachines], beforeMac)

        let applied = try await run(harness, ["allocation", "apply"])
        XCTAssertEqual(applied.exit, 0, applied.stdoutText)
        XCTAssertEqual(applied.result["dryRun"] as? Bool, false)
        if applied.result["changed"] as? Bool == true, applied.result["saved"] as? Bool == true {
            let proposed = try XCTUnwrap(applied.result["proposed"] as? [String: Any])
            XCTAssertEqual(rig.world.settings[pool: .macOS, \.numberOfVirtualMachines], proposed["macOS"] as? Int)
            XCTAssertEqual(rig.world.settings[pool: .linux, \.numberOfVirtualMachines], proposed["linux"] as? Int)
        } else {
            XCTAssertEqual(rig.world.settings[pool: .macOS, \.numberOfVirtualMachines], beforeMac)
        }
    }

    func testOpsCommandsExit69WhenTheAppIsClosedAndSchemaDescribesThem() async throws {
        let binary = try CLIBinaryHarness.requireBinary()
        let missing = CLIBinaryHarness(binary: binary, socketPath: "/tmp/tt-ops-missing-\(UUID().uuidString.prefix(8)).sock")
        for arguments in [
            ["events", "--duration", "0"], ["logs", "export"], ["history", "import"],
            ["allocation", "check"], ["allocation", "apply"]
        ] {
            let reply = try await missing.run(arguments)
            CLIEnvelope.assertValid(reply)
            XCTAssertEqual(reply.exit, 69, arguments.joined(separator: " "))
        }

        let schema = try await CLIBinaryHarness(binary: binary).run(["schema"], socketPath: .some(nil))
        CLIEnvelope.assertValid(schema)
        let commands = try XCTUnwrap(schema.result["commands"] as? [[String: Any]])
        let byName = Dictionary(uniqueKeysWithValues: commands.compactMap { command -> (String, [String: Any])? in
            guard let name = (command["words"] as? [String])?.joined(separator: " ") else {
                return nil
            }
            return (name, command)
        })
        let events = try XCTUnwrap(byName["events"])
        let flags = Set((events["flags"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String })
        XCTAssertTrue(flags.isSuperset(of: ["--since", "--last", "--type", "--count", "--duration"]))
        let details = events["details"] as? String ?? ""
        XCTAssertTrue(details.contains("seq"))
        XCTAssertTrue(details.contains("eventsTruncated"))
        XCTAssertEqual(events["streaming"] as? Bool, true)
        XCTAssertEqual(events["cliOnly"] as? Bool, true)
        XCTAssertEqual(byName["logs export"]?["cliOnly"] as? Bool, false)
        XCTAssertEqual(byName["history import"]?["cliOnly"] as? Bool, false)
        XCTAssertEqual(byName["allocation check"]?["cliOnly"] as? Bool, false)
        XCTAssertEqual(byName["allocation apply"]?["cliOnly"] as? Bool, false)
        let logs = try XCTUnwrap(byName["logs export"])
        let logFlags = Set((logs["flags"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String })
        XCTAssertTrue(logFlags.isSuperset(of: ["--bundle", "--output"]))
        XCTAssertNotNil(byName["history import"])
        XCTAssertNotNil(byName["allocation check"])
        let applyFlags = Set((byName["allocation apply"]?["flags"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String })
        XCTAssertTrue(applyFlags.contains("--dry-run"))

        let (rig, harness) = try await started()
        _ = rig
        for (arguments, name) in [
            (["logs", "export"], "logs export"),
            (["logs", "export", "--output", "/dev/null/nope/out.txt"], "logs export"),
            (["history", "import"], "history import"),
            (["allocation", "check"], "allocation check"),
            (["allocation", "apply", "--dry-run"], "allocation apply")
        ] as [([String], String)] {
            let reply = try await harness.run(arguments)
            CLIEnvelope.assertValid(reply)
            let command = try XCTUnwrap(byName[name])
            if reply.ok {
                ControlJSONSchemaCheck.assertValid(reply.json["result"] as Any, schema: try XCTUnwrap(command["resultSchema"] as? [String: Any]))
            } else {
                ControlJSONSchemaCheck.assertValid(reply.json["error"] as Any, schema: try XCTUnwrap(command["errorSchema"] as? [String: Any]))
            }
        }
        let streamed = try await harness.run(["events", "--duration", "0"])
        XCTAssertEqual(streamed.exit, 0)
        let eventSchema = try XCTUnwrap(byName["events"]?["resultSchema"] as? [String: Any])
        for line in streamed.lines {
            ControlJSONSchemaCheck.assertValid(line, schema: eventSchema)
        }
    }
}

private enum OpsBundleCheck {
    static func assertRedacts(_ archive: URL, secret: String) throws {
        let listing = try unzip(["-Z1", archive.path])
        for entry in ["manifest.json", "logs.txt", "status.json", "slots.json", "capacity.json", "vm-list.json", "history.json", "events.ndjson"] {
            XCTAssertTrue(listing.contains(entry), "bundle lists \(entry) in \(listing)")
            let body = try unzip(["-p", archive.path, entry])
            XCTAssertFalse(body.contains(secret), "\(entry) contained the planted secret")
        }
        XCTAssertTrue(try unzip(["-p", archive.path, "manifest.json"]).contains("logs.txt"))
    }

    private static func unzip(_ arguments: [String]) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = Pipe()
        try process.run()
        process.waitUntilExit()
        return String(bytes: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
    }
}

private struct ServedOps {
    var world: World
    var server: ControlServer
    var harness: CLIBinaryHarness
    var socket: String
}

private extension XCTestCase {
    func waitUntil(timeout: TimeInterval = 5, file: StaticString = #filePath, line: UInt = #line, _ condition: @escaping () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() {
                return
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTFail("condition not met", file: file, line: line)
    }
}
