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
}
