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
final class CLIBinaryHarnessHookAnalyticsTests: HookHarnessTestCase {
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

        let pastedToken = "ghp_" + String(repeating: "a1B2c3D4e5", count: 4)
        for field in ["key", "stepName", "template"] {
            var pastedObject: [String: Any] = [
                "kind": "cache", "repository": "example-org/app", "jobID": 81, "key": "k", "result": "hit",
                "sizeBytes": 1, "restoreSeconds": 1, "saveSeconds": 1, "persistent": false
            ]
            pastedObject[field] = "build-\(pastedToken)"
            let pasted = try await run(
                harness, ["analytics", "report"], stdin: JSONSerialization.data(withJSONObject: pastedObject)
            )
            XCTAssertEqual(pasted.exit, 2, "\(field): \(pasted.stdoutText)")
            XCTAssertEqual(pasted.code, "malformedReport")
            XCTAssertFalse(pasted.stdoutText.contains(pastedToken), field)
        }

        await rig.world.hooks.load()
        XCTAssertTrue(rig.world.hooks.stored.cache.isEmpty)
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
        XCTAssertEqual(rig.world.hooks.stored.cache.map(\.key), ["inbox"])
        XCTAssertEqual(rig.world.hooks.stored.cache.first?.result, .partial)
        XCTAssertFalse(FileManager.default.fileExists(atPath: inbox.appending(path: "ok.json").path))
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

    func testAFailedSaveDoesNotClaimTheReportWasStored() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "hooks-save-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
            try? FileManager.default.removeItem(at: folder)
        }

        let serve = try await serveHooks(folder: folder)
        defer { serve.stop() }
        _ = try await serve.harness.run(["settings", "set", "analytics.hooks.repositories", "example-org/app"])
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)

        let reported = try await serve.harness.run(
            ["analytics", "report"], stdin: cacheReport(jobID: 91, result: "hit")
        )
        CLIEnvelope.assertValid(reported)
        XCTAssertEqual(reported.exit, 0, reported.stdoutText)
        XCTAssertEqual(reported.result["accepted"] as? Bool, true)
        XCTAssertEqual(reported.result["stored"] as? Bool, false)
        XCTAssertEqual(reported.result["reason"] as? String, "storageProblem")
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appending(path: "hooks.json").path))

        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
        let cache = try await serve.harness.run(["analytics", "cache"])
        CLIEnvelope.assertValid(cache)
        XCTAssertEqual(cache.exit, 0, cache.stdoutText)
        XCTAssertEqual(cache.result["reports"] as? Int, 0)
        await serve.finish()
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
        XCTAssertTrue((report["details"] as? String ?? "").contains("storageProblem"))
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
}

private struct HookSchemaCase {
    var arguments: [String]
    var name: String
    var stdin: Data?
}
