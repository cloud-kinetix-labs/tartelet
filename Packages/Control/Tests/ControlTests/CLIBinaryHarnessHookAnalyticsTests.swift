import ControlData
import ControlProtocol
import Darwin
import Foundation
import GitHubDomain
import HistoryDomain
import VirtualMachineDomain
import XCTest

/// Cache and selective-execution hook reports through the shipped `tartelet` binary.
@MainActor
final class CLIBinaryHarnessHookAnalyticsTests: XCTestCase {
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
        rig.world.configurePoolsReady()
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

    func testHooksStayOffByDefaultAndADisabledReportStoresNothing() async throws {
        let (rig, harness) = try await started()
        try await seedJobs(rig, harness)

        let settings = try await run(harness, ["settings", "get", "analytics.hooks.repositories"])
        XCTAssertEqual(settings.exit, 0, settings.stdoutText)
        XCTAssertEqual((settings.result["settings"] as? [String: Any])?["analytics.hooks.repositories"] as? String, "")

        let disabled = try await run(harness, ["analytics", "report"], stdin: cacheReport(jobID: 81, result: "hit"))
        XCTAssertEqual(disabled.exit, 0, disabled.stdoutText)
        XCTAssertEqual(disabled.result["accepted"] as? Bool, false)
        XCTAssertEqual(disabled.result["stored"] as? Bool, false)
        XCTAssertEqual(disabled.result["reason"] as? String, "hooksDisabled")

        await rig.world.hooks.load()
        XCTAssertTrue(rig.world.hooks.stored.cache.isEmpty)
        XCTAssertFalse(rig.world.pools.isAnyStarted)

        let cache = try await run(harness, ["analytics", "cache"])
        XCTAssertEqual(cache.exit, 0, cache.stdoutText)
        XCTAssertEqual(cache.result["reports"] as? Int, 0)
        XCTAssertTrue(cache.result["hitRate"] is NSNull)
    }

    func testEnabledCacheAndSelectiveReportsAreSummarisedAndLinkedToJobs() async throws {
        let (rig, harness) = try await started()
        try await seedJobs(rig, harness)
        let enabled = try await run(harness, ["settings", "set", "analytics.hooks.repositories", "example-org/app"])
        XCTAssertEqual(enabled.exit, 0, enabled.stdoutText)

        let hit = try await run(harness, ["analytics", "report"], stdin: cacheReport(jobID: 81, result: "hit", restore: 1.5, save: 0.4, size: 1_024))
        XCTAssertEqual(hit.exit, 0, hit.stdoutText)
        XCTAssertEqual(hit.result["accepted"] as? Bool, true)
        XCTAssertEqual(hit.result["stored"] as? Bool, true)
        XCTAssertEqual(hit.result["jobID"] as? Int, 81)

        let miss = try await run(
            harness, ["analytics", "report"],
            stdin: cacheReport(jobID: 82, result: "miss", restore: 12, save: 8, size: 4_096, persistent: true)
        )
        XCTAssertEqual(miss.exit, 0, miss.stdoutText)

        let skipped = try await run(harness, ["analytics", "report"], stdin: selectiveSkipped(jobID: 83, saved: 40))
        XCTAssertEqual(skipped.exit, 0, skipped.stdoutText)
        let reduced = try await run(harness, ["analytics", "report"], stdin: selectiveReduced(jobID: 81, run: 12, skipped: 88, saved: 25))
        XCTAssertEqual(reduced.exit, 0, reduced.stdoutText)

        await rig.world.hooks.load()
        XCTAssertEqual(rig.world.hooks.stored.cache.count, 2)
        XCTAssertEqual(rig.world.hooks.stored.cache.map(\.jobID).sorted(), [81, 82])
        XCTAssertEqual(rig.world.hooks.stored.cache.first { $0.jobID == 81 }?.step, 2)
        XCTAssertEqual(rig.world.hooks.stored.selective.count, 2)

        let cache = try await run(harness, ["analytics", "cache", "--repo", "example-org/app"])
        XCTAssertEqual(cache.exit, 0, cache.stdoutText)
        XCTAssertEqual(cache.result["reports"] as? Int, 2)
        XCTAssertEqual(cache.result["hits"] as? Int, 1)
        XCTAssertEqual(cache.result["misses"] as? Int, 1)
        XCTAssertEqual((cache.result["hitRate"] as? NSNumber)?.doubleValue, 0.5)
        XCTAssertEqual((cache.result["restoreTotalSeconds"] as? NSNumber)?.doubleValue, 13.5)
        XCTAssertEqual((cache.result["saveTotalSeconds"] as? NSNumber)?.doubleValue, 8.4)
        XCTAssertEqual(cache.result["sizeTotalBytes"] as? Int, 5_120)
        XCTAssertEqual(cache.result["persistentReports"] as? Int, 1)
        let slow = try XCTUnwrap(cache.result["slowSetup"] as? [[String: Any]])
        XCTAssertEqual(slow.first?["jobID"] as? Int, 82)
        XCTAssertEqual((slow.first?["hitRate"] as? NSNumber)?.doubleValue, 0)

        let other = try await run(harness, ["analytics", "cache", "--repo", "example-org/other"])
        XCTAssertEqual(other.result["reports"] as? Int, 0)

        let selective = try await run(harness, ["analytics", "selective"])
        XCTAssertEqual(selective.exit, 0, selective.stdoutText)
        let skippedJobs = try XCTUnwrap(selective.result["skippedJobs"] as? [[String: Any]])
        XCTAssertEqual(skippedJobs.first?["jobID"] as? Int, 83)
        XCTAssertEqual((skippedJobs.first?["estimatedSavedSeconds"] as? NSNumber)?.doubleValue, 40)
        let reducedRuns = try XCTUnwrap(selective.result["reducedRuns"] as? [[String: Any]])
        XCTAssertEqual(reducedRuns.first?["testsRun"] as? Int, 12)
        XCTAssertEqual(reducedRuns.first?["testsSkipped"] as? Int, 88)
        XCTAssertEqual(selective.result["testsRun"] as? Int, 12)
        XCTAssertEqual(selective.result["testsSkipped"] as? Int, 88)
        XCTAssertEqual((selective.result["estimatedSavedSeconds"] as? NSNumber)?.doubleValue, 65)
        XCTAssertEqual(selective.result["unknownRepositories"] as? [String], ["example-org/other"])
    }

    func testMalformedSecretAndInjectedReportsAreRejectedWithoutChangingJobs() async throws {
        let (rig, harness) = try await started()
        try await seedJobs(rig, harness)
        _ = try await run(harness, ["settings", "set", "analytics.hooks.repositories", "example-org/app"])
        let before = rig.world.history.recordedJobs

        let malformed = try await run(harness, ["analytics", "report"], stdin: Data("not-json $(rm -rf /)".utf8))
        XCTAssertEqual(malformed.exit, 2, malformed.stdoutText)
        XCTAssertEqual(malformed.code, "malformedReport")

        let missing = try await run(harness, ["analytics", "report"], stdin: Data(#"{"kind":"cache","jobID":81}"#.utf8))
        XCTAssertEqual(missing.exit, 2, missing.stdoutText)
        XCTAssertEqual(missing.code, "malformedReport")

        let secret = "planted-hook-secret-never-store"
        let leakedJSON = """
            {"kind":"cache","repository":"example-org/app","jobID":81,"key":"k","result":"hit",\
            "sizeBytes":1,"restoreSeconds":1,"saveSeconds":1,"persistent":false,"token":"\(secret)"}
            """
        let leaked = try await run(harness, ["analytics", "report"], stdin: Data(leakedJSON.utf8))
        XCTAssertEqual(leaked.exit, 2, leaked.stdoutText)
        XCTAssertEqual(leaked.code, "malformedReport")
        XCTAssertFalse(leaked.stdoutText.contains(secret))

        let hugeIDJSON = """
            {"kind":"cache","repository":"example-org/app","jobID":1e20,"key":"k","result":"hit",\
            "sizeBytes":1,"restoreSeconds":1,"saveSeconds":1,"persistent":false}
            """
        let hugeID = try await run(harness, ["analytics", "report"], stdin: Data(hugeIDJSON.utf8))
        XCTAssertEqual(hugeID.exit, 2, hugeID.stdoutText)
        XCTAssertEqual(hugeID.code, "malformedReport")

        let maxIDJSON = """
            {"kind":"cache","repository":"example-org/app","jobID":9223372036854775807,"key":"max-id","result":"hit",\
            "sizeBytes":1,"restoreSeconds":1,"saveSeconds":1,"persistent":false}
            """
        let maxID = try await run(harness, ["analytics", "report"], stdin: Data(maxIDJSON.utf8))
        XCTAssertEqual(maxID.exit, 0, maxID.stdoutText)
        XCTAssertEqual(maxID.result["stored"] as? Bool, true)

        let hugeSecondsJSON = """
            {"kind":"cache","repository":"example-org/app","jobID":81,"key":"k","result":"hit",\
            "sizeBytes":1,"restoreSeconds":1e308,"saveSeconds":1,"persistent":false}
            """
        let hugeSeconds = try await run(harness, ["analytics", "report"], stdin: Data(hugeSecondsJSON.utf8))
        XCTAssertEqual(hugeSeconds.exit, 2, hugeSeconds.stdoutText)
        XCTAssertEqual(hugeSeconds.code, "malformedReport")

        let stillUp = try await run(harness, ["analytics", "cache"])
        XCTAssertEqual(stillUp.exit, 0, stillUp.stdoutText)

        await rig.world.hooks.load()
        XCTAssertEqual(rig.world.hooks.stored.cache.map(\.key), ["max-id"])
        XCTAssertEqual(rig.world.hooks.stored.cache.first?.jobID, Int.max)
        XCTAssertEqual(rig.world.history.recordedJobs, before)
        XCTAssertFalse(rig.world.pools.isAnyStarted)

        let inbox = rig.world.hookInbox
        try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
        let inboxJSON = """
            {"kind":"cache","repository":"example-org/app","jobID":81,"key":"inbox","result":"partial",\
            "sizeBytes":8,"restoreSeconds":2,"saveSeconds":0,"persistent":false,"step":2}
            """
        try Data(inboxJSON.utf8).write(to: inbox.appending(path: "ok.json"))
        try Data("../outside".utf8).write(to: inbox.appending(path: "bad name.json"))
        await rig.world.service.ingestHookInbox()
        await rig.world.hooks.load()
        XCTAssertEqual(Set(rig.world.hooks.stored.cache.map(\.key)), ["max-id", "inbox"])
        XCTAssertEqual(rig.world.hooks.stored.cache.first { $0.key == "inbox" }?.result, .partial)
        XCTAssertFalse(FileManager.default.fileExists(atPath: inbox.appending(path: "ok.json").path))

        let outside = FileManager.default.temporaryDirectory.appending(path: "hooks-outside-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: outside) }
        let planted = outside.appending(path: "secret.json")
        try Data(#"{"not":"a report"}"#.utf8).write(to: planted)
        try FileManager.default.removeItem(at: inbox)
        try FileManager.default.createSymbolicLink(at: inbox, withDestinationURL: outside)
        await rig.world.service.ingestHookInbox()
        XCTAssertTrue(FileManager.default.fileExists(atPath: planted.path), "a symlinked inbox deleted a file outside the store")
        await rig.world.hooks.load()
        XCTAssertEqual(Set(rig.world.hooks.stored.cache.map(\.key)), ["max-id", "inbox"])
    }

    private func serveHooks(folder: URL) async throws -> HookServe {
        let binary = try CLIBinaryHarness.requireBinary()
        let world = World(historyDirectory: folder)
        world.configurePoolsReady()
        let socket = "/tmp/tt-hk-\(UUID().uuidString.prefix(8)).sock"
        let server = ControlServer(
            socketPath: socket, logger: SilentLogger(),
            stream: { request, write in await world.service.stream(request, write: write) },
            handle: { request in await world.service.handle(request) }
        )
        XCTAssertEqual(server.start(), .listening)
        world.startTelemetry()
        return HookServe(
            world: world, server: server, harness: CLIBinaryHarness(binary: binary, socketPath: socket), socket: socket
        )
    }

    func testReadOnlyAnalyticsNeverRewriteTheHookStore() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "hooks-readonly-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let hooksFile = folder.appending(path: "hooks.json")

        let fresh = try await serveHooks(folder: folder)
        defer { fresh.stop() }
        for arguments in [["analytics", "cache"], ["analytics", "selective"]] {
            let reply = try await fresh.harness.run(arguments)
            XCTAssertEqual(reply.exit, 0, reply.stdoutText)
        }
        try await Task.sleep(nanoseconds: 400_000_000)
        await fresh.finish()
        XCTAssertFalse(FileManager.default.fileExists(atPath: hooksFile.path), "a read created hooks.json")

        let first = try await serveHooks(folder: folder)
        defer { first.stop() }
        _ = try await first.harness.run(["settings", "set", "analytics.hooks.templates", "mac-template"])
        let stored = try await first.harness.run(
            ["analytics", "report"], stdin: cacheReport(jobID: 91, result: "hit", template: "mac-template")
        )
        XCTAssertEqual(stored.exit, 0, stored.stdoutText)
        try await waitUntil { storedJSON(folder, named: "hooks.json", contains: 91) }
        await first.finish()
        let written = try fileIdentity(hooksFile)

        let second = try await serveHooks(folder: folder)
        defer { second.stop() }
        for arguments in [["analytics", "cache"], ["analytics", "selective"], ["analytics", "cache", "--repo", "example-org/app"]] {
            let reply = try await second.harness.run(arguments)
            XCTAssertEqual(reply.exit, 0, reply.stdoutText)
        }
        try await Task.sleep(nanoseconds: 400_000_000)
        await second.finish()
        let after = try fileIdentity(hooksFile)
        XCTAssertEqual(after.fileNumber, written.fileNumber, "a read replaced hooks.json")
        XCTAssertEqual(after.contents, written.contents)
    }

    func testAnalyticsCacheRejectsABadSinceAndHooksSurviveARestart() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "hooks-restart-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        let first = try await serveHooks(folder: folder)
        _ = try await first.harness.run(["settings", "set", "analytics.hooks.templates", "mac-template"])
        let stored = try await first.harness.run(
            ["analytics", "report"], stdin: cacheReport(jobID: 91, result: "hit", template: "mac-template")
        )
        CLIEnvelope.assertValid(stored)
        XCTAssertEqual(stored.exit, 0, stored.stdoutText)
        try await waitUntil {
            storedJSON(folder, named: "hooks.json", contains: 91)
        }
        await first.finish()

        let second = try await serveHooks(folder: folder)
        defer { second.stop() }
        let cache = try await second.harness.run(["analytics", "cache"])
        CLIEnvelope.assertValid(cache)
        XCTAssertEqual(cache.exit, 0, cache.stdoutText)
        XCTAssertEqual(cache.result["reports"] as? Int, 1)
        XCTAssertEqual(cache.result["hits"] as? Int, 1)
        await second.finish()

        var ledger = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(contentsOf: folder.appending(path: "hooks.json"))) as? [String: Any]
        )
        var storedCache = try XCTUnwrap(ledger["cache"] as? [[String: Any]])
        storedCache[0]["recordedAt"] = "2000-01-01T00:00:00Z"
        ledger["cache"] = storedCache
        try JSONSerialization.data(withJSONObject: ledger).write(to: folder.appending(path: "hooks.json"))

        let third = try await serveHooks(folder: folder)
        defer { third.stop() }
        let expired = try await third.harness.run(["analytics", "cache"])
        CLIEnvelope.assertValid(expired)
        XCTAssertEqual(expired.exit, 0, expired.stdoutText)
        XCTAssertEqual(expired.result["reports"] as? Int, 0)

        let bad = try await third.harness.run(["analytics", "cache", "--since", "nope"])
        CLIEnvelope.assertValid(bad)
        XCTAssertEqual(bad.exit, 2, bad.stdoutText)
        XCTAssertEqual(bad.code, "invalidSince")
    }

    func testHookCommandsExit69WhenClosedAndSchemaDescribesReports() async throws {
        let binary = try CLIBinaryHarness.requireBinary()
        let missing = CLIBinaryHarness(binary: binary, socketPath: "/tmp/tt-hk-missing-\(UUID().uuidString.prefix(8)).sock")
        for arguments in [["analytics", "cache"], ["analytics", "selective"], ["analytics", "report"]] {
            let reply = try await missing.run(arguments, stdin: cacheReport(jobID: 1, result: "hit"))
            CLIEnvelope.assertValid(reply)
            XCTAssertEqual(reply.exit, 69, arguments.joined(separator: " "))
        }

        let schema = try await CLIBinaryHarness(binary: binary).run(["schema"], socketPath: .some(nil))
        CLIEnvelope.assertValid(schema)
        XCTAssertNotNil(schema.result["hookReport"])
        let commands = try XCTUnwrap(schema.result["commands"] as? [[String: Any]])
        let byName = Dictionary(uniqueKeysWithValues: commands.compactMap { command -> (String, [String: Any])? in
            guard let name = (command["words"] as? [String])?.joined(separator: " ") else {
                return nil
            }
            return (name, command)
        })
        let report = try XCTUnwrap(byName["analytics report"])
        XCTAssertEqual(report["writes"] as? Bool, true)
        XCTAssertTrue((report["details"] as? String ?? "").contains("malformedReport"))
        let cache = try XCTUnwrap(byName["analytics cache"])
        XCTAssertEqual(cache["writes"] as? Bool, false)
        let flags = Set((cache["flags"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String })
        XCTAssertEqual(flags, ["--repo", "--since"])
        XCTAssertEqual(byName["analytics selective"]?["writes"] as? Bool, false)

        let (rig, harness) = try await started()
        try await seedJobs(rig, harness)
        _ = try await run(harness, ["settings", "set", "analytics.hooks.repositories", "example-org/app"])
        let cases = [
            HookSchemaCase(
                arguments: ["analytics", "report"], name: "analytics report",
                stdin: cacheReport(jobID: 81, result: "hit")
            ),
            HookSchemaCase(arguments: ["analytics", "report"], name: "analytics report", stdin: Data("nope".utf8)),
            HookSchemaCase(arguments: ["analytics", "cache"], name: "analytics cache", stdin: nil),
            HookSchemaCase(arguments: ["analytics", "cache", "--since", "nope"], name: "analytics cache", stdin: nil),
            HookSchemaCase(arguments: ["analytics", "selective"], name: "analytics selective", stdin: nil)
        ]
        for item in cases {
            let reply = try await harness.run(item.arguments, stdin: item.stdin)
            CLIEnvelope.assertValid(reply)
            let command = try XCTUnwrap(byName[item.name])
            if reply.ok {
                ControlJSONSchemaCheck.assertValid(
                    reply.json["result"] as Any, schema: try XCTUnwrap(command["resultSchema"] as? [String: Any])
                )
            } else {
                ControlJSONSchemaCheck.assertValid(
                    reply.json["error"] as Any, schema: try XCTUnwrap(command["errorSchema"] as? [String: Any])
                )
            }
        }
        _ = rig
    }

    private func seedJobs(_ rig: SlotRig, _ harness: CLIBinaryHarness) async throws {
        rig.world.historyClient.tokenError = nil
        rig.world.historyClient.repositories = ["example-org/app", "example-org/other"]
        let now = Date()
        rig.world.historyClient.jobs = [
            hookJob(id: 81, name: "unit", now: now, setup: 20, runner: "mac-template-1"),
            hookJob(id: 82, name: "slow-setup", now: now, setup: 90, runner: "mac-template-1"),
            hookJob(id: 83, name: "skip-me", now: now, setup: 5, runner: "mac-template-1"),
            GitHubWorkflowJob(
                id: 84, runID: 84, runAttempt: 1, workflowName: "CI", status: "completed", conclusion: "success",
                createdAt: now.addingTimeInterval(-80), startedAt: now.addingTimeInterval(-70),
                completedAt: now.addingTimeInterval(-40),
                labels: ["tartelet"], runnerName: "mac-template-1", name: "other",
                steps: [
                    GitHubWorkflowStep(
                        name: "Lint", number: 1, status: "completed", conclusion: "success",
                        startedAt: now.addingTimeInterval(-70), completedAt: now.addingTimeInterval(-40)
                    )
                ]
            )
        ]
        let imported = try await run(harness, ["history", "import"])
        XCTAssertEqual(imported.exit, 0, imported.stdoutText)
        await rig.world.history.load()
    }
}

private func hookJob(id: Int, name: String, now: Date, setup: TimeInterval, runner: String) -> GitHubWorkflowJob {
    let start = now.addingTimeInterval(-120)
    return GitHubWorkflowJob(
        id: id, runID: id, runAttempt: 1, workflowName: "CI", status: "completed", conclusion: "success",
        createdAt: now.addingTimeInterval(-180), startedAt: start, completedAt: now.addingTimeInterval(-20),
        labels: ["tartelet"], runnerName: runner, name: name,
        steps: [
            GitHubWorkflowStep(
                name: "Checkout", number: 1, status: "completed", conclusion: "success",
                startedAt: start, completedAt: start.addingTimeInterval(5)
            ),
            GitHubWorkflowStep(
                name: "Restore cache", number: 2, status: "completed", conclusion: "success",
                startedAt: start.addingTimeInterval(5), completedAt: start.addingTimeInterval(5 + setup)
            )
        ]
    )
}

private func cacheReport(
    jobID: Int, result: String, restore: Double = 1, save: Double = 1, size: Int = 100,
    persistent: Bool = false, template: String? = nil
) -> Data {
    var object: [String: Any] = [
        "kind": "cache",
        "repository": "example-org/app",
        "jobID": jobID,
        "step": 2,
        "stepName": "Restore cache",
        "key": "npm-\(jobID)",
        "result": result,
        "sizeBytes": size,
        "restoreSeconds": restore,
        "saveSeconds": save,
        "persistent": persistent
    ]
    if let template {
        object["template"] = template
    }
    return (try? JSONSerialization.data(withJSONObject: object)) ?? Data()
}

private func selectiveSkipped(jobID: Int, saved: Double) -> Data {
    (try? JSONSerialization.data(withJSONObject: [
        "kind": "selective",
        "repository": "example-org/app",
        "jobID": jobID,
        "outcome": "skipped",
        "estimatedSavedSeconds": saved
    ])) ?? Data()
}

private func selectiveReduced(jobID: Int, run: Int, skipped: Int, saved: Double) -> Data {
    (try? JSONSerialization.data(withJSONObject: [
        "kind": "selective",
        "repository": "example-org/app",
        "jobID": jobID,
        "outcome": "reduced",
        "testsRun": run,
        "testsSkipped": skipped,
        "estimatedSavedSeconds": saved
    ])) ?? Data()
}

private func storedJSON(_ folder: URL, named: String, contains jobID: Int) -> Bool {
    let url = folder.appending(path: named)
    guard let data = try? Data(contentsOf: url),
          let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let cache = object["cache"] as? [[String: Any]] else {
        return false
    }
    return cache.contains { $0["jobID"] as? Int == jobID }
}

private func waitUntil(timeout: TimeInterval = 5, _ condition: @escaping () -> Bool) async throws {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if condition() {
            return
        }
        try await Task.sleep(nanoseconds: 50_000_000)
    }
    XCTFail("timed out waiting for hook reports to land on disk")
}

@MainActor
private struct HookServe {
    var world: World
    var server: ControlServer
    var harness: CLIBinaryHarness
    var socket: String

    func stop() {
        world.stopTelemetry()
        server.stop()
        unlink(socket)
    }

    /// Stops the server and waits until nothing is left to write to the store.
    func finish() async {
        server.stop()
        unlink(socket)
        await world.stopTelemetryAndFlush()
    }
}

private func fileIdentity(_ url: URL) throws -> (fileNumber: Int, contents: Data) {
    let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
    return (try XCTUnwrap(attributes[.systemFileNumber] as? Int), try Data(contentsOf: url))
}

private struct HookSchemaCase {
    var arguments: [String]
    var name: String
    var stdin: Data?
}
