import ControlData
import ControlProtocol
import Foundation
import GitHubDomain
import HistoryDomain
import VirtualMachineDomain
import XCTest

/// `analytics autotune` safety through the shipped `tartelet` binary: capacity on a running pool, holdouts whose evidence
/// is missing, rollbacks against tightened limits or an unwritable state file, races with `settings set`, `disable` and
/// a dry run, and settings that must not crash the app.
@MainActor
final class CLIBinaryHarnessAutotuneSafetyTests: AutotuneHarnessTestCase {
    func testCapacityIsCheckedForAScaleUpOfARunningPool() async throws {
        let folder = folder()
        let serve = try await serve(folder)
        try await seedLinuxQueue(serve, folder: folder)
        try await set(serve, "autotune.linux.count", "1-3")
        try await tune(serve, ["enable"])
        let started = try await serve.harness.run(["pool", "start"])
        XCTAssertEqual(started.exit, 0, started.stdoutText)
        try await waitUntil { !serve.world.runners.running.isEmpty }

        serve.world.capacityHost.memoryPressure = .critical
        let held = try await tune(serve, ["run"])
        XCTAssertEqual(decisions(held).last?["reason"] as? String, "capacity", held.stdoutText)
        try await expect(serve, "linux.count", 1, "one more VM on a running pool still needs room")
        serve.world.capacityHost.memoryPressure = .normal
        serve.world.stopPools()
    }

    func testAHistoryThatCannotBeImportedKeepsTheHoldout() async throws {
        let (serve, folder) = try await changed()
        advance(serve, by: 3_660)
        try await seedLinuxQueue(serve, linuxCount: 2, folder: folder)
        serve.world.historyClient.tokenError = GitHubJobHistoryError.permissionNotGranted

        let blocked = try await tune(serve, ["run"])
        XCTAssertEqual(decisions(blocked).first?["action"] as? String, "skipped", blocked.stdoutText)
        XCTAssertEqual(decisions(blocked).first?["reason"] as? String, "historyUnavailable")
        let status = try await tune(serve, ["status"])
        XCTAssertFalse(status.result["pending"] is NSNull, "the change is judged later, not kept unjudged")
        try await expect(serve, "linux.count", 2)
    }

    func testRollbackNeverWritesAValueOutsideTheCurrentLimits() async throws {
        let (serve, folder) = try await changed()
        try await set(serve, "autotune.linux.count", "2-3")
        try await regress(serve, folder: folder)

        let judged = try await tune(serve, ["run"])
        XCTAssertEqual(decisions(judged).first?["action"] as? String, "kept", judged.stdoutText)
        XCTAssertEqual(decisions(judged).first?["reason"] as? String, "outsideLimits")
        try await expect(serve, "linux.count", 2, "1 is outside autotune.linux.count 2-3 now")
    }

    func testARollbackThatCannotSaveItsStateChangesNothing() async throws {
        let (serve, folder) = try await changed()
        try await regress(serve, folder: folder)
        let directory = serve.world.opsFolder.appending(path: "Autotune")
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: directory.path)

        let blocked = try await tune(serve, ["run"])
        XCTAssertEqual(decisions(blocked).first?["reason"] as? String, "stateUnwritable", blocked.stdoutText)
        try await expect(serve, "linux.count", 2, "no rollback without its block saved first")

        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        let rolled = try await tune(serve, ["run"])
        XCTAssertEqual(decisions(rolled).first?["action"] as? String, "rolledBack", rolled.stdoutText)
        try await expect(serve, "linux.count", 1)
        let again = try await tune(serve, ["status"])
        XCTAssertEqual((again.result["blocked"] as? [[String: Any]])?.first?["value"] as? String, "2")
    }

    func testTimedOutJobsCountAsFailures() async throws {
        let (serve, folder) = try await changed()
        let appliedAt = try await appliedAt(serve)
        gitHubHas(serve, linuxJobs(from: appliedAt.addingTimeInterval(-3_300), count: 25, queue: 20, firstID: 100)
            + linuxJobs(from: appliedAt.addingTimeInterval(120), count: 25, queue: 20, failures: 6, conclusion: "timed_out", firstID: 200))
        advance(serve, by: 3_660)
        try await seedLinuxQueue(serve, linuxCount: 2, folder: folder)

        let judged = try await tune(serve, ["run"])
        XCTAssertEqual(decisions(judged).first?["reason"] as? String, "failureRateRegression", judged.stdoutText)
        try await expect(serve, "linux.count", 1)
    }

    func testOneSlowJobOrOneFailureIsNotARegression() async throws {
        let (serve, folder) = try await changed()
        let appliedAt = try await appliedAt(serve)
        var during = linuxJobs(from: appliedAt.addingTimeInterval(120), count: 24, queue: 20, failures: 1, firstID: 200)
        during += linuxJobs(from: appliedAt.addingTimeInterval(1_800), count: 1, queue: 900, firstID: 300)
        gitHubHas(serve, linuxJobs(from: appliedAt.addingTimeInterval(-3_300), count: 25, queue: 20, firstID: 100) + during)
        advance(serve, by: 3_660)
        try await seedLinuxQueue(serve, linuxCount: 2, folder: folder)

        let judged = try await tune(serve, ["run"])
        XCTAssertEqual(decisions(judged).first?["reason"] as? String, "noRegression", judged.stdoutText)
        try await expect(serve, "linux.count", 2)
    }

    func testJobsThatStopFinishingRollBackRatherThanKeepUnjudged() async throws {
        let (serve, folder) = try await changed()
        let appliedAt = try await appliedAt(serve)
        gitHubHas(serve, linuxJobs(from: appliedAt.addingTimeInterval(-3_300), count: 25, queue: 20, firstID: 100)
            + linuxJobs(from: appliedAt.addingTimeInterval(120), count: 2, queue: 20, firstID: 200))
        advance(serve, by: 3_660)
        try await seedLinuxQueue(serve, linuxCount: 2, folder: folder)

        let judged = try await tune(serve, ["run"])
        XCTAssertEqual(decisions(judged).first?["reason"] as? String, "throughputDrop", judged.stdoutText)
        try await expect(serve, "linux.count", 1)
    }

    func testLimitsChangedDuringAPassAreReadAgainBeforeTheWrite() async throws {
        let folder = folder()
        let serve = try await serve(folder)
        try await seedLinuxQueue(serve, folder: folder)
        try await set(serve, "autotune.linux.count", "1-3")
        try await tune(serve, ["enable"])
        serve.world.capacityHost.readDelay = .milliseconds(1_500)

        async let pass = serve.harness.run(["analytics", "autotune", "run"])
        try await Task.sleep(for: .milliseconds(500))
        let narrowed = try await serve.harness.run(["settings", "set", "autotune.linux.count", "1-1"])
        XCTAssertEqual(narrowed.exit, 0, narrowed.stdoutText)
        let run = try await pass
        serve.world.capacityHost.readDelay = .zero

        XCTAssertEqual(decisions(run).last?["reason"] as? String, "limitsChanged", run.stdoutText)
        try await expect(serve, "linux.count", 1)
    }

    func testADryRunNeitherBlocksARealRunNorHidesAHoldoutFromDisable() async throws {
        let folder = folder()
        let serve = try await serve(folder)
        try await seedLinuxQueue(serve, folder: folder)
        try await set(serve, "autotune.linux.count", "1-3", "autotune.holdout", "1h")
        try await tune(serve, ["enable"])
        serve.world.capacityHost.readDelay = .milliseconds(1_500)

        async let dry = serve.harness.run(["analytics", "autotune", "run", "--dry-run"])
        try await Task.sleep(for: .milliseconds(500))
        let real = try await serve.harness.run(["analytics", "autotune", "run"])
        XCTAssertEqual(real.exit, 0, "a dry run in flight does not make a real run busy: \(real.stdoutText)")
        _ = try await dry
        try await expect(serve, "linux.count", 2)

        async let secondDry = serve.harness.run(["analytics", "autotune", "run", "--dry-run"])
        try await Task.sleep(for: .milliseconds(300))
        let off = try await serve.harness.run(["analytics", "autotune", "disable"])
        XCTAssertEqual(off.result["cancelledHoldout"] as? Bool, true, off.stdoutText)
        _ = try await secondDry
        serve.world.capacityHost.readDelay = .zero
        let status = try await tune(serve, ["status"])
        XCTAssertTrue(status.result["pending"] is NSNull, "disable cleared the holdout although a dry run was in flight")
    }

    func testDisableWorksWhenTheStateFileIsUnreadable() async throws {
        let serve = try await serve(folder())
        try await tune(serve, ["enable"])
        let directory = serve.world.opsFolder.appending(path: "Autotune")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: directory.appending(path: "autotune.json"))

        let off = try await tune(serve, ["disable"])
        XCTAssertEqual(off.exit, 0, off.stdoutText)
        XCTAssertEqual(off.result["enabled"] as? Bool, false)
        try await expect(serve, "autotune.enabled", false)
        let refused = try await tune(serve, ["enable"])
        XCTAssertEqual(refused.code, "stateUnreadable", "turning it on still needs a readable state")
    }

    func testADryRunWhileOffSaysItWouldCancelTheHoldoutAndChangesNothing() async throws {
        let folder = folder()
        let serve = try await serve(folder)
        try await seedLinuxQueue(serve, folder: folder)
        try await set(serve, "autotune.linux.count", "1-3", "autotune.holdout", "1h")
        try await tune(serve, ["enable"])
        try await tune(serve, ["run"])
        // An unreadable state file lets `disable` turn the controller off without cancelling the holdout.
        let file = serve.world.opsFolder.appending(path: "Autotune/autotune.json")
        let saved = try Data(contentsOf: file)
        try Data("not json".utf8).write(to: file)
        let off = try await tune(serve, ["disable"])
        XCTAssertEqual(off.result["cancelledHoldout"] as? Bool, false, off.stdoutText)
        try saved.write(to: file)

        let dry = try await tune(serve, ["run", "--dry-run"])
        let cancel = try XCTUnwrap(decisions(dry).first)
        XCTAssertEqual(cancel["action"] as? String, "cancelled", dry.stdoutText)
        let detail = cancel["detail"] as? String ?? ""
        XCTAssertTrue(detail.contains("would cancel the holdout"), detail)
        XCTAssertTrue(detail.contains("Dry run: nothing was changed."), detail)
        let status = try await tune(serve, ["status"])
        XCTAssertFalse(status.result["pending"] is NSNull, "a dry run cancels nothing")

        let real = try await serve.harness.run(["analytics", "autotune", "run"])
        XCTAssertEqual(real.code, "disabled", real.stdoutText)
        let audit = try await audited(serve)
        XCTAssertEqual(
            audit.last?["detail"] as? String,
            "Auto-tuning was turned off during the holdout. The change keeps its values and is no longer judged.", "\(audit)"
        )
    }

    func testATimedPassRecordsAnUnreadableStateFileOnce() async throws {
        let serve = try await serve(folder())
        try await tune(serve, ["enable"])
        let directory = serve.world.opsFolder.appending(path: "Autotune")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: directory.appending(path: "autotune.json"))

        await serve.world.service.autotuneTick()
        await serve.world.service.autotuneTick()
        let audit = try await audited(serve)
        XCTAssertEqual(audit.map { $0["reason"] as? String }, ["stateUnreadable"], "\(audit)")
    }

    func testDurationsOutsideTheirBoundsAreRefused() async throws {
        let serve = try await serve(folder())
        for value in ["1e20d", "1e308d", "30s", "91d"] {
            let reply = try await serve.harness.run(["settings", "set", "autotune.cooldown", value])
            XCTAssertEqual(reply.code, "invalidValue", "\(value): \(reply.stdoutText)")
        }
        try await set(serve, "autotune.holdout", "90d", "autotune.cooldown", "1m")
        let status = try await tune(serve, ["status"])
        XCTAssertEqual((status.result["guardrails"] as? [String: Any])?["holdoutSeconds"] as? Int, 7_776_000)
    }

    // MARK: Helpers

    /// A served World whose controller has just raised linux.count from 1 to 2, with a 1 h holdout and a 30 m cooldown.
    private func changed() async throws -> (HookServe, URL) {
        let folder = folder()
        let serve = try await serve(folder)
        try await seedLinuxQueue(serve, folder: folder)
        try await set(serve, "autotune.linux.count", "1-3", "autotune.holdout", "1h", "autotune.cooldown", "30m")
        try await tune(serve, ["enable"])
        let run = try await tune(serve, ["run"])
        XCTAssertEqual(targets(decisions(run).last), [["linux.count", "1", "2"]], run.stdoutText)
        return (serve, folder)
    }

    private func appliedAt(_ serve: HookServe) async throws -> Date {
        let status = try await tune(serve, ["status"])
        let pending = try XCTUnwrap(status.result["pending"] as? [String: Any])
        return try XCTUnwrap(ISO8601DateFormatter().date(from: pending["appliedAt"] as? String ?? ""))
    }

    /// Ends the holdout with queue waits ten times the period before.
    private func regress(_ serve: HookServe, folder: URL) async throws {
        let appliedAt = try await appliedAt(serve)
        gitHubHas(serve, linuxJobs(from: appliedAt.addingTimeInterval(-3_300), count: 25, queue: 60, firstID: 100)
            + linuxJobs(from: appliedAt.addingTimeInterval(120), count: 25, queue: 600, firstID: 200))
        advance(serve, by: 3_660)
        try await seedLinuxQueue(serve, linuxCount: 2, folder: folder)
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0 ..< 500 where !condition() {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(condition(), "timed out")
    }
}
