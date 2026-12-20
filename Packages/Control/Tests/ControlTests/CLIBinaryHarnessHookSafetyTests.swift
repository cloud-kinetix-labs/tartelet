import ControlData
import ControlProtocol
import Darwin
import Foundation
import GitHubDomain
import HistoryDomain
import VirtualMachineDomain
import XCTest

/// What hook reports and the inbox can and cannot do to the host: number limits, links, and writes to the store.
@MainActor
final class CLIBinaryHarnessHookSafetyTests: HookHarnessTestCase {
    func testOutOfRangeNumbersAreRefusedAndNeverCrashOrPoisonTheTotals() async throws {
        let (rig, harness) = try await started()
        try await seedJobs(rig, harness)
        _ = try await run(harness, ["settings", "set", "analytics.hooks.repositories", "example-org/app"])

        let cache = #"{"kind":"cache","repository":"example-org/app","jobID":%JOB%,"key":"k","result":"hit","sizeBytes":%SIZE%,"#
            + #""restoreSeconds":%RESTORE%,"saveSeconds":%SAVE%,"persistent":false,"step":%STEP%}"#
        let selective = #"{"kind":"selective","repository":"example-org/app","jobID":%JOB%,"outcome":"reduced","#
            + #""testsRun":%RUN%,"testsSkipped":1,"estimatedSavedSeconds":%SAVED%}"#
        let huge = "9223372036854775807"
        let hugeSeconds = "1e308"
        let refused: [(String, [String: String])] = [
            (cache, ["JOB": huge]),
            (cache, ["JOB": "9007199254740993"]),
            (cache, ["STEP": huge]),
            (cache, ["SIZE": huge]),
            (cache, ["SIZE": "4611686018427387904"]),
            (cache, ["RESTORE": hugeSeconds]),
            (cache, ["SAVE": hugeSeconds]),
            (selective, ["JOB": huge]),
            (selective, ["RUN": huge]),
            (selective, ["SAVED": hugeSeconds])
        ]
        let fine = ["JOB": "81", "SIZE": "1024", "RESTORE": "1", "SAVE": "1", "STEP": "2", "RUN": "3", "SAVED": "4"]
        func fill(_ template: String, _ values: [String: String]) -> Data {
            Data(values.reduce(template) { $0.replacingOccurrences(of: "%\($1.key)%", with: $1.value) }.utf8)
        }
        for (template, overrides) in refused {
            let reply = try await run(
                harness, ["analytics", "report"], stdin: fill(template, fine.merging(overrides) { _, new in new })
            )
            XCTAssertEqual(reply.exit, 2, "\(overrides): \(reply.stdoutText)")
            XCTAssertEqual(reply.code, "malformedReport", "\(overrides)")
        }

        for template in [cache, selective] {
            let body = fill(template, fine)
            let accepted = try await run(harness, ["analytics", "report"], stdin: body)
            XCTAssertEqual(accepted.exit, 0, accepted.stdoutText)
            XCTAssertEqual(accepted.result["stored"] as? Bool, true)
        }
        let summary = try await run(harness, ["analytics", "cache"])
        XCTAssertEqual(summary.exit, 0, summary.stdoutText)
        XCTAssertEqual(summary.result["reports"] as? Int, 1)
        let reduced = try await run(harness, ["analytics", "selective"])
        XCTAssertEqual(reduced.exit, 0, reduced.stdoutText)
    }

    func testHugeStoredValuesNeverBreakTheCacheSummary() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "hooks-huge-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let hooksFile = folder.appending(path: "hooks.json")

        let first = try await serveHooks(folder: folder)
        defer { first.stop() }
        _ = try await first.harness.run(["settings", "set", "analytics.hooks.templates", "mac-template"])
        let stored = try await first.harness.run(
            ["analytics", "report"], stdin: cacheReport(jobID: 91, result: "hit", template: "mac-template")
        )
        XCTAssertEqual(stored.exit, 0, stored.stdoutText)
        try await waitUntil { storedJSON(folder, named: "hooks.json", contains: 91) }
        await first.finish()

        var ledger = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: hooksFile)) as? [String: Any])
        var heavy = try XCTUnwrap((ledger["cache"] as? [[String: Any]])?.first)
        heavy["sizeBytes"] = 4_611_686_018_427_387_904
        heavy["restoreSeconds"] = 1e308
        var twin = heavy
        twin["key"] = "other"
        ledger["cache"] = [heavy, twin]
        try JSONSerialization.data(withJSONObject: ledger).write(to: hooksFile)

        let restarted = try await serveHooks(folder: folder)
        defer { restarted.stop() }
        let reply = try await restarted.harness.run(["analytics", "cache"])
        CLIEnvelope.assertValid(reply)
        XCTAssertEqual(reply.exit, 0, reply.stdoutText)
        XCTAssertEqual(reply.result["reports"] as? Int, 2)
        let selective = try await restarted.harness.run(["analytics", "selective"])
        XCTAssertEqual(selective.exit, 0, selective.stdoutText)
        await restarted.finish()
    }

    func testASymlinkedInboxIsNeverReadOrEmptied() async throws {
        let (rig, harness) = try await started()
        try await seedJobs(rig, harness)
        _ = try await run(harness, ["settings", "set", "analytics.hooks.repositories", "example-org/app"])

        let victim = FileManager.default.temporaryDirectory.appending(path: "hook-victim-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: victim, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: victim) }
        try Data("not json".utf8).write(to: victim.appending(path: "junk.json"))
        try inboxReport(key: "from-victim").write(to: victim.appending(path: "valid.json"))

        let inbox = rig.world.hookInbox
        try FileManager.default.removeItem(at: inbox)
        try FileManager.default.createSymbolicLink(at: inbox, withDestinationURL: victim)

        let reply = try await run(harness, ["analytics", "report"], stdin: cacheReport(jobID: 82, result: "miss"))
        XCTAssertEqual(reply.exit, 0, reply.stdoutText)
        await rig.world.service.ingestHookInbox()
        await rig.world.hooks.load()

        XCTAssertTrue(FileManager.default.fileExists(atPath: victim.appending(path: "junk.json").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: victim.appending(path: "valid.json").path))
        XCTAssertEqual(rig.world.hooks.stored.cache.map(\.key), ["npm-82"])
    }

    func testSymlinkedReportsInTheInboxAreSkippedAndTheirTargetsKept() async throws {
        let (rig, harness) = try await started()
        try await seedJobs(rig, harness)
        _ = try await run(harness, ["settings", "set", "analytics.hooks.repositories", "example-org/app"])

        let outside = FileManager.default.temporaryDirectory.appending(path: "hook-outside-\(UUID().uuidString).json")
        try inboxReport(key: "outside").write(to: outside)
        defer { try? FileManager.default.removeItem(at: outside) }
        let inbox = rig.world.hookInbox
        try FileManager.default.createSymbolicLink(at: inbox.appending(path: "link.json"), withDestinationURL: outside)
        try inboxReport(key: "inbox").write(to: inbox.appending(path: "ok.json"))
        try FileManager.default.createSymbolicLink(at: inbox.appending(path: "twin.json"), withDestinationURL: inbox.appending(path: "ok.json"))

        await rig.world.service.ingestHookInbox()
        await rig.world.hooks.load()

        XCTAssertEqual(rig.world.hooks.stored.cache.map(\.key), ["inbox"], "a link, even one inside the inbox, is never read")
        XCTAssertTrue(FileManager.default.fileExists(atPath: outside.path))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: inbox.path), [])
    }

    func testRejectedInboxEntriesNeverBlockLaterReports() async throws {
        let (rig, harness) = try await started()
        try await seedJobs(rig, harness)
        _ = try await run(harness, ["settings", "set", "analytics.hooks.repositories", "example-org/app"])

        let inbox = rig.world.hookInbox
        try FileManager.default.createDirectory(at: inbox.appending(path: "0dir.json"), withIntermediateDirectories: true)
        for index in 0 ..< 250 {
            try Data().write(to: inbox.appending(path: String(format: "a-%03d.json", index)))
            try Data("{}".utf8).write(to: inbox.appending(path: String(format: "b %03d.json", index)))
        }
        try inboxReport(key: "late").write(to: inbox.appending(path: "z.json"))

        await rig.world.service.ingestHookInbox()
        await rig.world.hooks.load()

        XCTAssertEqual(rig.world.hooks.stored.cache.map(\.key), ["late"])
        let left = try FileManager.default.contentsOfDirectory(atPath: inbox.path)
        XCTAssertEqual(left.filter { $0.hasPrefix("b ") }, [], "rejected files are deleted")
        XCTAssertEqual(left.filter { $0.hasPrefix("a-") }.count, 250, "an empty file may still be mid-write, so it stays")
        XCTAssertTrue(left.contains("0dir.json"))
        XCTAssertFalse(left.contains("z.json"))
    }

    func testAStoredJobCannotClaimAnOptedInTemplateItDidNotRunOn() async throws {
        let (rig, harness) = try await started()
        try await seedJobs(rig, harness)
        _ = try await run(harness, ["settings", "set", "analytics.hooks.templates", "evil-template"])

        let spoofed = try await run(
            harness, ["analytics", "report"],
            stdin: cacheReport(jobID: 81, result: "hit", template: "evil-template")
        )
        XCTAssertEqual(spoofed.exit, 0, spoofed.stdoutText)
        XCTAssertEqual(spoofed.result["accepted"] as? Bool, false)
        XCTAssertEqual(spoofed.result["stored"] as? Bool, false)
        XCTAssertEqual(spoofed.result["reason"] as? String, "hooksDisabled")
        await rig.world.hooks.load()
        XCTAssertTrue(rig.world.hooks.stored.cache.isEmpty)

        _ = try await run(harness, ["settings", "set", "analytics.hooks.templates", "mac-template"])
        let matched = try await run(harness, ["analytics", "report"], stdin: cacheReport(jobID: 81, result: "hit"))
        XCTAssertEqual(matched.exit, 0, matched.stdoutText)
        XCTAssertEqual(matched.result["accepted"] as? Bool, true)
        XCTAssertEqual(matched.result["stored"] as? Bool, true)
        await rig.world.hooks.load()
        XCTAssertEqual(rig.world.hooks.stored.cache.map(\.jobID), [81])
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

    func testAFailedSaveIsReportedInsteadOfClaimedAsStored() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "hooks-unsaved-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
            try? FileManager.default.removeItem(at: folder)
        }
        let serve = try await serveHooks(folder: folder)
        defer { serve.stop() }
        _ = try await serve.harness.run(["settings", "set", "analytics.hooks.repositories", "example-org/app"])

        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)
        let failed = try await serve.harness.run(["analytics", "report"], stdin: cacheReport(jobID: 91, result: "hit"))
        XCTAssertEqual(failed.exit, 0, failed.stdoutText)
        XCTAssertEqual(failed.result["accepted"] as? Bool, true)
        XCTAssertEqual(failed.result["stored"] as? Bool, false, "claimed a report stored that never reached the disk")
        XCTAssertEqual(failed.result["reason"] as? String, "saveFailed")

        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        let saved = try await serve.harness.run(["analytics", "report"], stdin: cacheReport(jobID: 92, result: "hit"))
        XCTAssertEqual(saved.result["stored"] as? Bool, true, saved.stdoutText)
        XCTAssertNil(saved.result["reason"] as? String)
        XCTAssertTrue(storedJSON(folder, named: "hooks.json", contains: 91), "the unsaved report is saved with the next one")
        XCTAssertTrue(storedJSON(folder, named: "hooks.json", contains: 92))
        await serve.finish()
    }
}
