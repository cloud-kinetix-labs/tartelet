import ControlData
import ControlProtocol
import Foundation
import GitHubDomain
import HistoryDomain
import XCTest

/// `analytics autotune` holdouts through the shipped `tartelet` binary: rollback on a regression, keep without one,
/// and disabling mid-holdout.
@MainActor
final class CLIBinaryHarnessAutotuneHoldoutTests: AutotuneHarnessTestCase {
    func testRegressionDuringTheHoldoutRollsBackAndIsAudited() async throws {
        let folder = folder()
        let serve = try await serve(folder)
        try await seedLinuxQueue(serve, folder: folder)
        try await set(serve, "autotune.linux.count", "1-3", "autotune.cooldown", "30m", "autotune.holdout", "1h")
        try await tune(serve, ["enable"])
        let appliedAt = now(serve)
        try await tune(serve, ["run"])
        try await expect(serve, "linux.count", 2)

        let history = linuxJobs(from: appliedAt.addingTimeInterval(-3_300), count: 25, queue: 60, firstID: 100)
            + linuxJobs(from: appliedAt.addingTimeInterval(300), count: 25, queue: 600, firstID: 200)
        advance(serve, by: 3_660)
        gitHubHas(serve, history)
        try await seedLinuxQueue(serve, linuxCount: 2, folder: folder)
        let judged = try await tune(serve, ["run"])
        let rollback = try XCTUnwrap(decisions(judged).first)
        XCTAssertEqual(rollback["action"] as? String, "rolledBack", judged.stdoutText)
        XCTAssertEqual(rollback["reason"] as? String, "queueWaitRegression")
        XCTAssertEqual(targets(rollback), [["linux.count", "2", "1"]])
        XCTAssertEqual(evidence(rollback)["queueWaitP75SecondsBefore"], 60)
        XCTAssertEqual(evidence(rollback)["queueWaitP75SecondsDuring"], 600)
        XCTAssertEqual(evidence(rollback)["jobsDuring"], 25)
        try await expect(serve, "linux.count", 1)

        let status = try await tune(serve, ["status"])
        XCTAssertEqual((status.result["blocked"] as? [[String: Any]])?.first?["value"] as? String, "2")
        advance(serve, by: 1_860)
        gitHubHas(serve, history)
        try await seedLinuxQueue(serve, folder: folder)
        let again = try await tune(serve, ["run"])
        XCTAssertEqual(decisions(again).first?["reason"] as? String, "rolledBackBefore", again.stdoutText)
        try await expect(serve, "linux.count", 1)

        let audit = try await audited(serve)
        XCTAssertEqual(audit.map { $0["outcome"] as? String }, ["changed", "rolledBack", "skipped"])
        let change = audit[0]
        XCTAssertEqual(change["arguments"] as? [String], ["linux.count", "1", "2"])
        XCTAssertEqual(change["reason"] as? String, "recommended")
        XCTAssertFalse((change["detail"] as? String ?? "").isEmpty)
        XCTAssertFalse((change["evidence"] as? [Any] ?? []).isEmpty)
        XCTAssertEqual(audit[1]["arguments"] as? [String], ["linux.count", "2", "1"])
        XCTAssertEqual(evidence(audit[1])["queueWaitP75SecondsDuring"], 600)
        XCTAssertEqual(audit[2]["reason"] as? String, "rolledBackBefore")

        try await tune(serve, ["enable"])
        let rearmed = try await tune(serve, ["run"])
        XCTAssertEqual(targets(decisions(rearmed).last), [["linux.count", "1", "2"]], "enable forgets rejected values")
    }

    func testHoldoutWithoutRegressionKeepsTheChange() async throws {
        let folder = folder()
        let serve = try await serve(folder)
        try await seedLinuxQueue(serve, folder: folder)
        try await set(serve, "autotune.linux.count", "1-3", "autotune.holdout", "1h")
        try await tune(serve, ["enable"])
        let appliedAt = now(serve)
        try await tune(serve, ["run"])

        // One failure in 25 before and during, and queue waits that barely move, are no regression.
        let history = linuxJobs(from: appliedAt.addingTimeInterval(-3_300), count: 25, queue: 40, failures: 1, firstID: 100)
            + linuxJobs(from: appliedAt.addingTimeInterval(300), count: 25, queue: 45, failures: 1, firstID: 200)
        advance(serve, by: 3_660)
        gitHubHas(serve, history)
        try await seedLinuxQueue(serve, linuxCount: 2, folder: folder)
        let judged = try await tune(serve, ["run"])
        let kept = try XCTUnwrap(decisions(judged).first)
        XCTAssertEqual(kept["action"] as? String, "kept", judged.stdoutText)
        XCTAssertEqual(kept["reason"] as? String, "noRegression")
        XCTAssertEqual(evidence(kept)["failureRateDuring"], 0.04)
        try await expect(serve, "linux.count", 2)
        let settled = try await tune(serve, ["status"])
        XCTAssertTrue(settled.result["pending"] is NSNull)

        // Many more failures during a holdout roll back even when queue waits improve.
        let failing = linuxJobs(from: appliedAt.addingTimeInterval(3_660 - 3_000), count: 25, queue: 40, failures: 1, firstID: 300)
            + linuxJobs(from: appliedAt.addingTimeInterval(3_660 + 300), count: 25, queue: 10, failures: 8, firstID: 400)
        try await set(serve, "autotune.cooldown", "1m")
        advance(serve, by: 120)
        try await seedLinuxQueue(serve, linuxCount: 2, folder: folder)
        let second = try await tune(serve, ["run"])
        XCTAssertEqual(targets(decisions(second).last), [["linux.count", "2", "3"]], second.stdoutText)
        advance(serve, by: 3_660)
        gitHubHas(serve, failing)
        try await seedLinuxQueue(serve, linuxCount: 3, folder: folder)
        let rolled = try await tune(serve, ["run"])
        XCTAssertEqual(decisions(rolled).first?["reason"] as? String, "failureRateRegression", rolled.stdoutText)
        try await expect(serve, "linux.count", 2)
    }

    func testDisableDuringTheHoldoutKeepsValuesAndStopsEveryChange() async throws {
        let folder = folder()
        let serve = try await serve(folder)
        try await seedLinuxQueue(serve, folder: folder)
        try await set(serve, "autotune.linux.count", "1-3", "autotune.holdout", "1h", "autotune.cooldown", "30m")
        try await tune(serve, ["enable"])
        let appliedAt = now(serve)
        try await tune(serve, ["run"])
        try await expect(serve, "linux.count", 2)

        let off = try await tune(serve, ["disable"])
        XCTAssertEqual(off.result["enabled"] as? Bool, false)
        XCTAssertEqual(off.result["changed"] as? Bool, true)
        XCTAssertEqual(off.result["cancelledHoldout"] as? Bool, true)
        try await expect(serve, "linux.count", 2, "disabling leaves the values as they are")

        // A regression that would roll back, after the holdout: nothing happens while it is off.
        let history = linuxJobs(from: appliedAt.addingTimeInterval(-3_300), count: 25, queue: 20, firstID: 100)
            + linuxJobs(from: appliedAt.addingTimeInterval(300), count: 25, queue: 900, firstID: 200)
        advance(serve, by: 3_660)
        gitHubHas(serve, history)
        try await seedLinuxQueue(serve, linuxCount: 2, folder: folder)
        let refused = try await tune(serve, ["run"])
        XCTAssertEqual(refused.code, "disabled")
        await serve.world.service.autotuneTick()
        try await expect(serve, "linux.count", 2)
        let status = try await tune(serve, ["status"])
        XCTAssertEqual(status.result["enabled"] as? Bool, false)
        XCTAssertTrue(status.result["pending"] is NSNull)
        XCTAssertEqual((status.result["lastDecision"] as? [String: Any])?["action"] as? String, "cancelled")
        let outcomes = try await audited(serve).map { $0["outcome"] as? String }
        XCTAssertEqual(outcomes, ["changed", "cancelled"])

        // Re-enabling does not resurrect the cancelled holdout; the next change starts from what is set now.
        try await tune(serve, ["enable"])
        let next = try await tune(serve, ["run"])
        XCTAssertEqual(targets(decisions(next).last), [["linux.count", "2", "3"]], next.stdoutText)
    }
}
