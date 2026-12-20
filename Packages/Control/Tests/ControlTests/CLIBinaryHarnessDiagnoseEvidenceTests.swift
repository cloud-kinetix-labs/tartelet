import ControlData
import ControlProtocol
import Foundation
import HistoryDomain
import XCTest

/// `analytics diagnose` through the shipped binary: stores stay untouched, and advice needs evidence that supports it.
@MainActor
final class CLIBinaryHarnessDiagnoseEvidenceTests: DiagnoseHarnessTestCase {
    func testDiagnoseNeverRewritesExpiresOrRenamesStoresAcrossRestarts() async throws {
        let folder = folder()
        let expired = DiagnoseSeed.record(DiagnoseSeed.Job(
            id: 27_000, workflow: "CI", name: "old", pool: .macOS, created: DiagnoseSeed.at(day: 40, hour: 9), queue: 5
        ))
        let expiredReport = DiagnoseSeed.cache(27_000, key: "old", result: .hit, restore: 5, day: 40)
        try await DiagnoseSeed.write(
            folder, fleet: nil, jobs: [expired] + DiagnoseScenarios.localHistory(), cache: [expiredReport] + DiagnoseScenarios.cacheReports()
        )
        try Data("not a fleet store".utf8).write(to: folder.appending(path: "fleet.json"))
        let before = try tree(folder)

        let first = try await diagnose(try await serve(folder))
        let unknownHost = try await diagnose(try await serve(folder), ["--host", "fleet-studio"])
        let restarted = try await diagnose(try await serve(folder))

        XCTAssertEqual(try tree(folder), before, "no store is rewritten, expired or set aside")
        XCTAssertEqual(first.stdout, restarted.stdout, "a restart over the same files answers the same bytes")
        for reply in [first, unknownHost] {
            XCTAssertEqual(reply.exit, 0, reply.stdoutText)
            XCTAssertNotNil(reply.result["storageProblem"] as? String)
            XCTAssertEqual(coverage(reply)["vmRightSize"]?["reason"] as? String, "fleetStoreUnreadable")
        }
        XCTAssertEqual(coverage(first)["redundantCI"]?["status"] as? String, "recommended")
    }

    func testMemoryAdviceComesFromEnoughVMReadingsAndNeverFromHostPressureAlone() async throws {
        let folder = folder()
        try await DiagnoseEvidenceScenarios.memory(folder)
        let reply = try await diagnose(try await serve(folder))
        XCTAssertEqual(reply.exit, 0, reply.stdoutText)
        let sizes = recommendations(reply).filter { $0["type"] as? String == "vmRightSize" }
        XCTAssertEqual(sizes.compactMap { ($0["target"] as? [String: Any])?["host"] as? String }, ["fleet-full"], reply.stdoutText)
        let full = try XCTUnwrap(sizes.first)
        XCTAssertGreaterThan(number(full["confidence"]) ?? 0, 0.5, "direct VM memory use is not capped like host pressure")
        XCTAssertFalse((full["summary"] as? String ?? "").contains("pressure"), "no pressure text without pressure")
        let change = (full["changes"] as? [[String: Any]])?.first { $0["name"] as? String == "memoryBytes" }
        XCTAssertEqual(number(change?["to"]), Double(12 * DiagnoseSeed.gib))
        XCTAssertEqual((full["estimatedUtilizationChange"] as? [String: Any])?["metric"] as? String, "vmMemoryPeakPercent")
    }

    func testPoolMixNeedsJobsOnBothPoolsAndIdleHostsNeedDaysOfReadings() async throws {
        let folder = folder()
        try await DiagnoseEvidenceScenarios.thinPoolMix(folder)
        let reply = try await diagnose(try await serve(folder))
        XCTAssertEqual(reply.exit, 0, reply.stdoutText)
        XCTAssertFalse(recommendations(reply).contains { $0["type"] as? String == "poolRebalance" }, reply.stdoutText)
        XCTAssertEqual(coverage(reply)["poolRebalance"]?["status"] as? String, "noFinding")
    }

    func testHostFilterKeepsItsOwnRebalanceCandidateAndWithholdsAnOldSnapshot() async throws {
        let folder = folder()
        try await DiagnoseEvidenceScenarios.rebalanceForHost(folder)
        let serve = try await serve(folder)

        let fleet = try await diagnose(serve)
        let winner = try first(fleet, type: "poolRebalance")
        XCTAssertEqual((winner["apply"] as? [String: Any])?["host"] as? String, "fleet-studio")
        XCTAssertEqual(number((winner["evidence"] as? [[String: Any]])?.first { $0["metric"] as? String == "poolVMs" }?["value"]), 4)

        let other = try await diagnose(serve, ["--host", "fleet-other"])
        let mine = try first(other, type: "poolRebalance")
        XCTAssertEqual((mine["apply"] as? [String: Any])?["host"] as? String, "fleet-other")
        XCTAssertEqual((mine["apply"] as? [String: Any])?["command"] as? String, "tartelet settings set linux.count 2")

        let old = try await diagnose(serve, ["--host", "fleet-old"])
        XCTAssertEqual(coverage(old)["poolRebalance"]?["reason"] as? String, "noPoolCounts", old.stdoutText)
    }

    func testCancelledAndUnnamedRunsAreNotDuplicatesAndTemplatesNeedJobHistory() async throws {
        let withHistory = folder()
        try await DiagnoseEvidenceScenarios.localOnly(withHistory, history: true)
        let runs = try await diagnose(try await serve(withHistory))
        XCTAssertEqual(coverage(runs)["redundantCI"]?["status"] as? String, "noFinding", runs.stdoutText)
        XCTAssertEqual(coverage(runs)["preinstalledTemplate"]?["reason"] as? String, "noJobHistory", "no stored job names the pool")

        let without = folder()
        try await DiagnoseEvidenceScenarios.localOnly(without, history: false)
        let none = try await diagnose(try await serve(without))
        XCTAssertEqual(coverage(none)["preinstalledTemplate"]?["status"] as? String, "withheld", none.stdoutText)
        XCTAssertEqual(coverage(none)["preinstalledTemplate"]?["reason"] as? String, "noJobHistory")
    }

    func testASecondNameForTheSameMacDiagnosesThatMac() async throws {
        let folder = folder()
        try await DiagnoseEvidenceScenarios.aliases(folder)
        let serve = try await serve(folder)

        let named = try await diagnose(serve, ["--host", "fleet-a"])
        let alias = try await diagnose(serve, ["--host", "fleet-b"])
        XCTAssertEqual(alias.exit, 0, alias.stdoutText)
        XCTAssertEqual(try first(alias, type: "vmRightSize")["type"] as? String, "vmRightSize", alias.stdoutText)
        XCTAssertNotEqual(coverage(alias)["poolRebalance"]?["reason"] as? String, "noPoolCounts", alias.stdoutText)
        XCTAssertNotEqual(coverage(alias)["timeOfDayShift"]?["reason"] as? String, "tooFewDays", alias.stdoutText)
        XCTAssertTrue(
            (named.result["recommendations"] as? NSArray)?.isEqual(alias.result["recommendations"] as? NSArray) == true,
            "both names give the same advice about the same Mac"
        )
        XCTAssertTrue((named.result["coverage"] as? NSArray)?.isEqual(alias.result["coverage"] as? NSArray) == true)
        let used = (alias.result["hosts"] as? [[String: Any]] ?? []).reduce(into: [String: Bool]()) { used, host in
            used[host["name"] as? String ?? ""] = host["used"] as? Bool
        }
        XCTAssertEqual(used, ["fleet-a": true, "fleet-b": true, "fleet-mine": false, "local": false])

        let mine = try await diagnose(serve, ["--host", "fleet-mine"])
        XCTAssertNotEqual(coverage(mine)["redundantCI"]?["reason"] as? String, "localDataOnly", "fleet-mine is this Mac")
    }

    func testUnreadableHistoryAndHookFilesAreReportedAsStorage() async throws {
        let folder = folder()
        try await DiagnoseEvidenceScenarios.aliases(folder)
        try Data("not job history".utf8).write(to: folder.appending(path: "job-history.json"))
        try Data("not hook reports".utf8).write(to: folder.appending(path: "hooks.json"))
        let before = try tree(folder)
        let serve = try await serve(folder)

        let reply = try await diagnose(serve)
        XCTAssertEqual(try tree(folder), before, "nothing is set aside or rewritten")
        XCTAssertEqual(coverage(reply)["vmRightSize"]?["status"] as? String, "recommended", "the readable fleet store still answers")
        XCTAssertEqual(reply.exit, 0, reply.stdoutText)
        let problem = try XCTUnwrap(reply.result["storageProblem"] as? String, reply.stdoutText)
        XCTAssertTrue(problem.contains("history could not be read"), problem)
        XCTAssertTrue(problem.contains("hook reports could not be read"), problem)
        let reasons = ["redundantCI": "jobHistoryUnreadable", "selectiveTests": "jobHistoryUnreadable",
                       "cacheKey": "hookStoreUnreadable", "preinstalledTemplate": "hookStoreUnreadable"]
        for (type, reason) in reasons {
            XCTAssertEqual(coverage(reply)[type]?["reason"] as? String, reason, type)
            let detail = coverage(reply)[type]?["detail"] as? String ?? ""
            XCTAssertTrue(detail.contains("unreadable.json"), detail)
            XCTAssertFalse(detail.contains("No imported job") || detail.contains("collect nothing until"), detail)
        }

        // Another analytics command loads both stores, which sets the unreadable files aside. Diagnose then answers
        // for the files as they are now, the same as a server that never saw the old ones.
        let loading = try await serve.harness.run(["analytics", "cache"])
        XCTAssertEqual(loading.exit, 0, loading.stdoutText)
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appending(path: "job-history.unreadable.json").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appending(path: "hooks.unreadable.json").path))
        let loaded = try await diagnose(serve)
        let fresh = try await diagnose(try await self.serve(folder))
        XCTAssertEqual(loaded.stdoutText, fresh.stdoutText)
        XCTAssertTrue(loaded.result["storageProblem"] is NSNull, loaded.stdoutText)
        XCTAssertEqual(coverage(loaded)["redundantCI"]?["reason"] as? String, "noJobHistory")
        XCTAssertEqual(coverage(loaded)["cacheKey"]?["reason"] as? String, "noHookData")
    }

    func testAReadErrorEndsOnceTheStoreIsReadableAgain() async throws {
        let folder = folder()
        try await DiagnoseSeed.write(folder, fleet: nil, jobs: DiagnoseScenarios.localHistory(), cache: [])
        try Data("not hook reports".utf8).write(to: folder.appending(path: "hooks.json"))
        let running = try await serve(folder)
        let unreadable = try await diagnose(running)
        XCTAssertEqual(coverage(unreadable)["selectiveTests"]?["reason"] as? String, "hookStoreUnreadable", unreadable.stdoutText)

        // The remedy: the app sets the unreadable file aside when it loads hook reports, then saves new ones.
        let enabled = try await running.harness.run(["settings", "set", "analytics.hooks.repositories", DiagnoseSeed.app])
        XCTAssertEqual(enabled.exit, 0, enabled.stdoutText)
        for index in 0 ..< 12 {
            let report = try JSONSerialization.data(withJSONObject: [
                "kind": "cache", "repository": DiagnoseSeed.app, "jobID": 28_000 + index, "step": 2, "stepName": "Restore cache",
                "key": "npm-deps", "result": "hit", "sizeBytes": 1_000, "restoreSeconds": 2, "saveSeconds": 1, "persistent": false
            ])
            let stored = try await running.harness.run(["analytics", "report"], stdin: report)
            XCTAssertEqual(stored.result["stored"] as? Bool, true, stored.stdoutText)
        }

        let remedied = try await diagnose(running)
        let fresh = try await diagnose(try await serve(folder))
        XCTAssertTrue(fresh.result["storageProblem"] is NSNull, fresh.stdoutText)
        XCTAssertEqual(coverage(fresh)["selectiveTests"]?["status"] as? String, "recommended", fresh.stdoutText)
        XCTAssertEqual(remedied.stdoutText, fresh.stdoutText, "the reply follows the stored files, not what the app once loaded")
    }

    func testOneUnreadableStoreWithholdsOnlyTheAdviceThatNeedsIt() async throws {
        let history = folder()
        try await DiagnoseEvidenceScenarios.localOnly(history, history: false)
        try Data("not job history".utf8).write(to: history.appending(path: "job-history.json"))
        let noHistory = try await diagnose(try await serve(history))
        XCTAssertEqual(noHistory.exit, 0, noHistory.stdoutText)
        XCTAssertEqual(coverage(noHistory)["preinstalledTemplate"]?["reason"] as? String, "jobHistoryUnreadable", noHistory.stdoutText)
        XCTAssertEqual(coverage(noHistory)["redundantCI"]?["reason"] as? String, "jobHistoryUnreadable")
        XCTAssertNotEqual(coverage(noHistory)["cacheKey"]?["status"] as? String, "withheld", "hook reports still answer")

        let hooks = folder()
        try await DiagnoseSeed.write(hooks, fleet: nil, jobs: DiagnoseScenarios.localHistory(), cache: [])
        try Data("not hook reports".utf8).write(to: hooks.appending(path: "hooks.json"))
        let noHooks = try await diagnose(try await serve(hooks))
        XCTAssertEqual(noHooks.exit, 0, noHooks.stdoutText)
        XCTAssertEqual(coverage(noHooks)["selectiveTests"]?["reason"] as? String, "hookStoreUnreadable", noHooks.stdoutText)
        XCTAssertEqual(coverage(noHooks)["cacheKey"]?["reason"] as? String, "hookStoreUnreadable")
        XCTAssertEqual(coverage(noHooks)["redundantCI"]?["status"] as? String, "recommended", "job history still answers")
    }
}
