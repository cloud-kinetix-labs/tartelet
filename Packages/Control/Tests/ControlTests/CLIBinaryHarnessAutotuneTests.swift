import ControlData
import ControlProtocol
import Foundation
import HistoryDomain
import VirtualMachineDomain
import XCTest

/// `analytics autotune` through the shipped `tartelet` binary, over stores seeded in a temporary folder, with a service
/// clock the test moves past cooldowns and holdouts.
@MainActor
final class CLIBinaryHarnessAutotuneTests: AutotuneHarnessTestCase {
    func testOffByDefaultRefusesToRunAndChangesNothing() async throws {
        let folder = folder()
        let serve = try await serve(folder)
        try await seedLinuxQueue(serve, folder: folder)

        let status = try await tune(serve, ["status"])
        XCTAssertEqual(status.exit, 0, status.stdoutText)
        XCTAssertEqual(status.result["enabled"] as? Bool, false)
        let guardrails = try XCTUnwrap(status.result["guardrails"] as? [String: Any])
        XCTAssertTrue(guardrails["linuxCount"] is NSNull, "no limits until someone sets them")
        XCTAssertEqual(guardrails["cooldownSeconds"] as? Int, 86_400)
        XCTAssertEqual(guardrails["regressionPercent"] as? Int, 50)
        XCTAssertTrue(status.result["pending"] is NSNull)
        XCTAssertTrue(status.result["lastDecision"] is NSNull)
        try await expect(serve, "autotune.enabled", false)

        let run = try await tune(serve, ["run"])
        XCTAssertEqual(run.exit, 1, run.stdoutText)
        XCTAssertEqual(run.code, "disabled")
        await serve.world.service.autotuneTick()
        try await expect(serve, "linux.count", 1)
        let audit = try await audited(serve)
        XCTAssertTrue(audit.isEmpty, "\(audit)")

        // Limits are explicit, but even with them nothing moves until it is enabled.
        try await set(serve, "autotune.linux.count", "1-3")
        let stillOff = try await tune(serve, ["run"])
        XCTAssertEqual(stillOff.code, "disabled")
        try await expect(serve, "linux.count", 1)

        let backwards = try await serve.harness.run(["settings", "set", "autotune.linux.count", "3-1"])
        XCTAssertEqual(backwards.exit, 2)
        XCTAssertEqual(backwards.code, "invalidValue")
        let tooMany = try await serve.harness.run(["settings", "set", "autotune.macOS.count", "1-5"])
        XCTAssertEqual(tooMany.code, "invalidValue", "the macOS guest limit caps the range: \(tooMany.stdoutText)")
        let badDuration = try await serve.harness.run(["settings", "set", "autotune.holdout", "soon"])
        XCTAssertEqual(badDuration.code, "invalidValue")

        let enabled = try await tune(serve, ["enable"])
        XCTAssertEqual(enabled.result["enabled"] as? Bool, true)
        XCTAssertEqual(enabled.result["changed"] as? Bool, true)
        try await expect(serve, "autotune.enabled", true)
    }

    func testDryRunReportsTheChangeAndAppliesNothing() async throws {
        let folder = folder()
        let serve = try await serve(folder)
        try await seedLinuxQueue(serve, folder: folder)
        try await set(serve, "autotune.linux.count", "1-3")
        let state = serve.world.opsFolder.appending(path: "Autotune/autotune.json")

        let whileOff = try await tune(serve, ["run", "--dry-run"])
        XCTAssertEqual(whileOff.exit, 0, whileOff.stdoutText)
        XCTAssertEqual(whileOff.result["dryRun"] as? Bool, true)
        XCTAssertEqual(whileOff.result["enabled"] as? Bool, false)
        XCTAssertEqual(decisions(whileOff).last?["action"] as? String, "changed", "a dry run shows what it would do, on or off")

        try await tune(serve, ["enable"])
        let stateBefore = try tree(state.deletingLastPathComponent())
        let dry = try await tune(serve, ["run", "--dry-run"])
        let change = try XCTUnwrap(decisions(dry).last)
        XCTAssertEqual(change["action"] as? String, "changed")
        XCTAssertEqual(change["reason"] as? String, "recommended")
        XCTAssertEqual(change["type"] as? String, "poolRebalance")
        XCTAssertEqual(targets(change), [["linux.count", "1", "2"]])
        XCTAssertEqual(evidence(change)["queueWaitP90Seconds"], 600)
        let detail = change["detail"] as? String ?? ""
        XCTAssertFalse(detail.contains("Applied"), "a dry run must not say it applied the change: \(detail)")
        XCTAssertTrue(detail.contains("Would apply"), detail)
        XCTAssertTrue(detail.contains("Dry run: nothing was changed."), detail)

        try await expect(serve, "linux.count", 1, "nothing applied")
        let status = try await tune(serve, ["status"])
        XCTAssertTrue(status.result["pending"] is NSNull)
        XCTAssertTrue(status.result["lastDecision"] is NSNull)
        XCTAssertTrue((status.result["cooldowns"] as? [Any] ?? []).isEmpty)
        let none = try await audited(serve)
        XCTAssertTrue(none.isEmpty)
        XCTAssertEqual(try tree(state.deletingLastPathComponent()), stateBefore, "a dry run saves no controller state")

        let real = try await tune(serve, ["run"])
        XCTAssertEqual(targets(decisions(real).last), [["linux.count", "1", "2"]])
        let realDetail = decisions(real).last?["detail"] as? String ?? ""
        XCTAssertTrue(realDetail.contains(" Applied; judged after the holdout ends at "), realDetail)
        XCTAssertFalse(realDetail.contains("Dry run"), realDetail)
        try await expect(serve, "linux.count", 2)
    }

    func testGuardrailsClampSkipAndCheckCapacity() async throws {
        let folder = folder()
        let serve = try await serve(folder)
        try await seedLinuxQueue(serve, folder: folder)
        try await tune(serve, ["enable"])

        let unlimited = try await tune(serve, ["run"])
        XCTAssertEqual(decisions(unlimited).map { $0["reason"] as? String }, ["noLimits"])
        XCTAssertEqual(targets(decisions(unlimited).first), [["linux.count", "1", "2"]])

        try await set(serve, "autotune.linux.count", "1-1")
        let pinned = try await tune(serve, ["run"])
        XCTAssertEqual(decisions(pinned).first?["reason"] as? String, "atLimit")
        try await expect(serve, "linux.count", 1)

        try await set(serve, "autotune.linux.count", "1-3", "autotune.minimumConfidence", "90")
        let unsure = try await tune(serve, ["run"])
        XCTAssertEqual(decisions(unsure).first?["reason"] as? String, "belowConfidence", "diagnose gave 75%")

        try await set(serve, "autotune.minimumConfidence", "50")
        serve.world.capacityHost.memoryPressure = .critical
        let full = try await tune(serve, ["run"])
        XCTAssertEqual(decisions(full).first?["reason"] as? String, "capacity", full.stdoutText)
        try await expect(serve, "linux.count", 1)
        serve.world.capacityHost.memoryPressure = .normal

        try await set(serve, "linux.count", "3")
        let stale = try await tune(serve, ["run"])
        XCTAssertEqual(decisions(stale).first?["reason"] as? String, "staleAdvice", "advice from 1 is not applied to 3")
        try await expect(serve, "linux.count", 3)

        // VM size: diagnose advises 2 vCPUs for the 3 vCPU macOS template; only a listed template of that size is used.
        let sizeFolder = self.folder()
        let sized = try await self.serve(sizeFolder)
        try await seedOversizedMac(sized, folder: sizeFolder)
        try await tune(sized, ["enable"])
        try await set(sized, "autotune.vcpus", "3-8", "autotune.memoryGiB", "4-16")
        let floor = try await tune(sized, ["run"])
        XCTAssertEqual(decisions(floor).first?["type"] as? String, "vmRightSize")
        XCTAssertEqual(decisions(floor).first?["reason"] as? String, "atLimit", "2 vCPUs is below autotune.vcpus 3-8")

        try await set(sized, "autotune.vcpus", "2-8")
        let unlisted = try await tune(sized, ["run"])
        XCTAssertEqual(decisions(unlisted).first?["reason"] as? String, "noMatchingTemplate")

        sized.world.capacityHost.specs["mac-small"] = GuestSpec(os: .macOS, cpuCount: 2, memoryBytes: 4 * DiagnoseSeed.gib)
        sized.world.capacityHost.specs["mac-large"] = GuestSpec(os: .macOS, cpuCount: 6, memoryBytes: 4 * DiagnoseSeed.gib)
        try await set(sized, "autotune.templates", "mac-large,mac-small")
        let switched = try await tune(sized, ["run"])
        XCTAssertEqual(decisions(switched).last?["action"] as? String, "changed", switched.stdoutText)
        XCTAssertEqual(targets(decisions(switched).last), [["macOS.template", "mac-template", "mac-small"]])
        try await expect(sized, "macOS.template", "mac-small")
    }

    func testCooldownHoldsTheSameTargetUntilItEnds() async throws {
        let folder = folder()
        let serve = try await serve(folder)
        try await seedLinuxQueue(serve, folder: folder)
        try await set(serve, "autotune.linux.count", "1-3", "autotune.cooldown", "2h", "autotune.holdout", "1h")
        try await tune(serve, ["enable"])
        let appliedAt = now(serve)

        let first = try await tune(serve, ["run"])
        XCTAssertEqual(targets(decisions(first).last), [["linux.count", "1", "2"]])
        let holding = try await tune(serve, ["run"])
        XCTAssertEqual(decisions(holding).map { $0["reason"] as? String }, ["holdoutRunning"])
        let during = try await tune(serve, ["status"])
        let pending = try XCTUnwrap(during.result["pending"] as? [String: Any])
        XCTAssertEqual(targets(pending), [["linux.count", "1", "2"]])
        XCTAssertEqual(during.result["nextEligibleAt"] as? String, pending["holdoutEndsAt"] as? String)

        advance(serve, by: 3_660)
        gitHubHas(serve, [])
        try await seedLinuxQueue(serve, linuxCount: 2, folder: folder)
        let judged = try await tune(serve, ["run"])
        XCTAssertEqual(decisions(judged).first?["action"] as? String, "kept")
        XCTAssertEqual(decisions(judged).first?["reason"] as? String, "insufficientEvidence", "no job ran during the holdout")

        let cooling = try await tune(serve, ["run"])
        XCTAssertEqual(decisions(cooling).first?["reason"] as? String, "cooldown", cooling.stdoutText)
        XCTAssertEqual(targets(decisions(cooling).first), [["linux.count", "2", "3"]])
        try await expect(serve, "linux.count", 2)
        let status = try await tune(serve, ["status"])
        let cooldowns = status.result["cooldowns"] as? [[String: Any]] ?? []
        XCTAssertEqual(cooldowns.map { $0["key"] as? String }, ["linux.count"])
        let until = try XCTUnwrap(ISO8601DateFormatter().date(from: cooldowns.first?["until"] as? String ?? ""))
        XCTAssertEqual(until.timeIntervalSince(appliedAt), 7_200, accuracy: 5)
        XCTAssertEqual(status.result["nextEligibleAt"] as? String, cooldowns.first?["until"] as? String, "every limited target is cooling down")
        XCTAssertEqual((status.result["lastDecision"] as? [String: Any])?["reason"] as? String, "cooldown")

        advance(serve, by: 3_600)
        try await seedLinuxQueue(serve, linuxCount: 2, folder: folder)
        let after = try await tune(serve, ["run"])
        XCTAssertEqual(targets(decisions(after).last), [["linux.count", "2", "3"]], after.stdoutText)
        try await expect(serve, "linux.count", 3)

        let reasons = try await audited(serve).map { $0["reason"] as? String }
        XCTAssertEqual(reasons, ["recommended", "holdoutRunning", "insufficientEvidence", "cooldown", "recommended"])
    }

    func testAStateFileThatCannotBeSavedBlocksTheChange() async throws {
        let folder = folder()
        let serve = try await serve(folder)
        try await seedLinuxQueue(serve, folder: folder)
        try await set(serve, "autotune.linux.count", "1-3")
        try await tune(serve, ["enable"])
        let directory = serve.world.opsFolder.appending(path: "Autotune")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: directory.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path) }

        let run = try await tune(serve, ["run"])
        XCTAssertEqual(decisions(run).last?["reason"] as? String, "stateUnwritable", run.stdoutText)
        try await expect(serve, "linux.count", 1, "no change without a saved holdout")
    }

    func testWithheldAdviceIsSkippedOnceWithItsReason() async throws {
        let serve = try await serve(folder())
        try await set(serve, "autotune.linux.count", "1-3")
        try await tune(serve, ["enable"])
        for _ in 0 ..< 3 {
            let run = try await tune(serve, ["run"])
            XCTAssertEqual(run.exit, 0, run.stdoutText)
            XCTAssertEqual(decisions(run).map { $0["reason"] as? String }, ["withheld"])
        }
        let audit = try await audited(serve)
        XCTAssertEqual(audit.count, 1, "a repeated skip is audited once: \(audit)")
        XCTAssertTrue((audit.first?["detail"] as? String ?? "").contains("poolRebalance"))
        try await expect(serve, "linux.count", 1)
    }
}
