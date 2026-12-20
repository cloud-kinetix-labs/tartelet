import ControlData
import ControlProtocol
import Foundation
import GitHubDomain
import HistoryDomain
import VirtualMachineDomain
import XCTest

/// Rollback through the shipped `tartelet` binary: a regression undoes the controller's own change to the exact value it
/// started from, even when that value lay outside the limits, and a template change rolls back like a count does.
@MainActor
final class CLIBinaryHarnessAutotuneRollbackTests: AutotuneHarnessTestCase {
    func testAChangeFromBelowTheLimitsRollsBackToItsStartingValue() async throws {
        let (serve, folder) = try await changed(limits: "2-4", to: "2")
        try await regress(serve, folder: folder, count: 2)

        let judged = try await tune(serve, ["run"])
        XCTAssertEqual(decisions(judged).first?["action"] as? String, "rolledBack", judged.stdoutText)
        XCTAssertEqual(targets(decisions(judged).first), [["linux.count", "2", "1"]])
        try await expect(serve, "linux.count", 1, "the controller's own change is undone, though 1 is below 2-4")
    }

    func testAChangeTheLimitsStretchedBeyondTheAdviceRollsBackToItsStartingValue() async throws {
        let (serve, folder) = try await changed(limits: "3-5", to: "3")
        try await regress(serve, folder: folder, count: 3)

        let judged = try await tune(serve, ["run"])
        XCTAssertEqual(decisions(judged).first?["action"] as? String, "rolledBack", judged.stdoutText)
        XCTAssertEqual(targets(decisions(judged).first), [["linux.count", "3", "1"]])
        try await expect(serve, "linux.count", 1)
    }

    func testLimitsTightenedAfterAChangeFromOutsideThemStillAllowItsRollback() async throws {
        let (serve, folder) = try await changed(limits: "2-4", to: "2")
        try await set(serve, "autotune.linux.count", "2-3")
        try await regress(serve, folder: folder, count: 2)

        let judged = try await tune(serve, ["run"])
        XCTAssertEqual(decisions(judged).first?["action"] as? String, "rolledBack", "1 was outside before and after: \(judged.stdoutText)")
        try await expect(serve, "linux.count", 1)
    }

    func testADryRunRollbackSaysItWouldRollBackAndChangesNothing() async throws {
        let (serve, folder) = try await changed(limits: "1-4", to: "2")
        try await regress(serve, folder: folder, count: 2)
        // A dry run judges the jobs already stored, so import them as a real run would.
        let imported = try await serve.harness.run(["history", "import"])
        XCTAssertEqual(imported.exit, 0, imported.stdoutText)

        let dry = try await tune(serve, ["run", "--dry-run"])
        let rollback = try XCTUnwrap(decisions(dry).first)
        XCTAssertEqual(rollback["action"] as? String, "rolledBack", dry.stdoutText)
        let detail = rollback["detail"] as? String ?? ""
        XCTAssertFalse(detail.contains("Rolled back"), "a dry run must not say it rolled back: \(detail)")
        XCTAssertTrue(detail.contains("Would roll back to the previous values."), detail)
        XCTAssertTrue(detail.contains("Dry run: nothing was changed."), detail)
        try await expect(serve, "linux.count", 2, "a dry run writes nothing")

        let judged = try await tune(serve, ["run"])
        let real = decisions(judged).first?["detail"] as? String ?? ""
        XCTAssertTrue(real.hasSuffix(" Rolled back to the previous values."), real)
        try await expect(serve, "linux.count", 1)
    }

    func testATemplateChangeRollsBackOnARegression() async throws {
        let serve = try await templateChangeThatRegressed()

        let judged = try await tune(serve, ["run"])
        let rollback = try XCTUnwrap(decisions(judged).first)
        XCTAssertEqual(rollback["action"] as? String, "rolledBack", judged.stdoutText)
        XCTAssertEqual(rollback["reason"] as? String, "queueWaitRegression")
        XCTAssertEqual(evidence(rollback)["jobsBefore"], 25, "jobs on the old template's runners still count as this Mac's")
        XCTAssertEqual(targets(rollback), [["macOS.template", "mac-small", "mac-template"]])
        try await expect(serve, "macOS.template", "mac-template")
    }

    func testADryRunPredictsTheRefusalOfATemplateRollbackWhileThePoolRuns() async throws {
        let serve = try await templateChangeThatRegressed()
        let started = try await serve.harness.run(["pool", "start"])
        XCTAssertEqual(started.exit, 0, started.stdoutText)
        try await waitUntil { !serve.world.runners.running.isEmpty }
        // A dry run judges the jobs already stored, so import them as a real run would.
        let imported = try await serve.harness.run(["history", "import"])
        XCTAssertEqual(imported.exit, 0, imported.stdoutText)

        let dryRun = try await tune(serve, ["run", "--dry-run"])
        let realRun = try await tune(serve, ["run"])
        let dry = try XCTUnwrap(decisions(dryRun).first, dryRun.stdoutText)
        let real = try XCTUnwrap(decisions(realRun).first, realRun.stdoutText)
        XCTAssertEqual(real["action"] as? String, "skipped")
        XCTAssertEqual(real["reason"] as? String, "refused")
        XCTAssertEqual(dry["action"] as? String, real["action"] as? String, "a dry run keeps the action a real pass takes: \(dry)")
        XCTAssertEqual(dry["reason"] as? String, real["reason"] as? String, "\(dry)")
        XCTAssertEqual(targets(dry), targets(real))
        let detail = dry["detail"] as? String ?? ""
        XCTAssertTrue(detail.contains("macOS.template cannot change while the macOS pool is running"), detail)
        XCTAssertTrue(detail.contains("Dry run: nothing was changed."), detail)
        try await expect(serve, "macOS.template", "mac-small", "the refused rollback is retried once the pool stops")
        serve.world.stopPools()
    }

    // MARK: Helpers

    /// `mac-template` switched to `mac-small`, then a holdout whose queue waits are ten times the period before.
    private func templateChangeThatRegressed() async throws -> HookServe {
        let folder = folder()
        let serve = try await serve(folder)
        try await seedOversizedMac(serve, folder: folder)
        serve.world.capacityHost.specs["mac-small"] = GuestSpec(os: .macOS, cpuCount: 2, memoryBytes: 4 * DiagnoseSeed.gib)
        try await set(
            serve, "autotune.vcpus", "2-8", "autotune.memoryGiB", "4-16", "autotune.templates", "mac-small",
            "autotune.holdout", "1h", "autotune.cooldown", "30m"
        )
        try await tune(serve, ["enable"])
        let switched = try await tune(serve, ["run"])
        XCTAssertEqual(targets(decisions(switched).last), [["macOS.template", "mac-template", "mac-small"]], switched.stdoutText)
        let appliedAt = try await appliedAt(serve)

        // Runners are named after their template, so the jobs before ran on mac-template-1 and those during on mac-small-1.
        gitHubHas(serve, macJobs(from: appliedAt.addingTimeInterval(-3_300), count: 25, queue: 60, runner: "mac-template-1", firstID: 100)
            + macJobs(from: appliedAt.addingTimeInterval(120), count: 25, queue: 600, runner: "mac-small-1", firstID: 200))
        advance(serve, by: 3_660)
        try await seedOversizedMac(serve, folder: folder)
        return serve
    }

    /// linux.count 1 with `autotune.linux.count` `limits`; the controller's first run moves it to `to`.
    private func changed(limits: String, to: String) async throws -> (HookServe, URL) {
        let folder = folder()
        let serve = try await serve(folder)
        try await seedLinuxQueue(serve, folder: folder)
        try await set(serve, "autotune.linux.count", limits, "autotune.holdout", "1h", "autotune.cooldown", "30m")
        try await tune(serve, ["enable"])
        let run = try await tune(serve, ["run"])
        XCTAssertEqual(targets(decisions(run).last), [["linux.count", "1", to]], run.stdoutText)
        try await expect(serve, "linux.count", Int(to) ?? 0)
        return (serve, folder)
    }

    private func appliedAt(_ serve: HookServe) async throws -> Date {
        let status = try await tune(serve, ["status"])
        let pending = try XCTUnwrap(status.result["pending"] as? [String: Any])
        return try XCTUnwrap(ISO8601DateFormatter().date(from: pending["appliedAt"] as? String ?? ""))
    }

    /// Ends the holdout with queue waits ten times the period before.
    private func regress(_ serve: HookServe, folder: URL, count: Int) async throws {
        let appliedAt = try await appliedAt(serve)
        gitHubHas(serve, linuxJobs(from: appliedAt.addingTimeInterval(-3_300), count: 25, queue: 60, firstID: 100)
            + linuxJobs(from: appliedAt.addingTimeInterval(120), count: 25, queue: 600, firstID: 200))
        advance(serve, by: 3_660)
        try await seedLinuxQueue(serve, linuxCount: count, folder: folder)
    }
}
