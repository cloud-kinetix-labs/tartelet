import ControlData
import ControlProtocol
import Darwin
import Foundation
import GitHubDomain
import HistoryDomain
import VirtualMachineDomain
import XCTest

/// What the `analytics autotune` harness tests share: a served World whose clock can move, stores in a temporary folder,
/// and replies checked against the schema `tartelet schema` publishes.
@MainActor
class AutotuneHarnessTestCase: DiagnoseHarnessTestCase {
    typealias Job = DiagnoseSeed.Job

    func world(_ serve: HookServe) -> World {
        serve.world
    }

    /// The time the control service reads now.
    func now(_ serve: HookServe) -> Date {
        Date().addingTimeInterval(serve.world.serviceClockOffset)
    }

    func waitUntil(_ condition: @escaping () -> Bool) async throws {
        for _ in 0 ..< 500 where !condition() {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(condition(), "timed out")
    }

    func advance(_ serve: HookServe, by seconds: TimeInterval) {
        serve.world.serviceClockOffset += seconds
    }

    @discardableResult
    func tune(
        _ serve: HookServe, _ arguments: [String], file: StaticString = #filePath, line: UInt = #line
    ) async throws -> CLIBinaryHarness.Reply {
        let reply = try await serve.harness.run(["analytics", "autotune"] + arguments)
        try await assertSchema(serve, reply, words: ["analytics", "autotune", arguments[0]], file: file, line: line)
        return reply
    }

    @discardableResult
    func set(_ serve: HookServe, _ pairs: String..., file: StaticString = #filePath, line: UInt = #line) async throws -> CLIBinaryHarness.Reply {
        let reply = try await serve.harness.run(["settings", "set"] + pairs)
        XCTAssertEqual(reply.exit, 0, reply.stdoutText, file: file, line: line)
        return reply
    }

    func setting(_ serve: HookServe, _ key: String) async throws -> Any? {
        let reply = try await serve.harness.run(["settings", "get", key])
        return (reply.result["settings"] as? [String: Any])?[key]
    }

    func expect<Value: Equatable>(
        _ serve: HookServe, _ key: String, _ expected: Value, _ message: String = "", file: StaticString = #filePath, line: UInt = #line
    ) async throws {
        let value = try await setting(serve, key) as? Value
        XCTAssertEqual(value, expected, "\(key) \(message)", file: file, line: line)
    }

    func assertSchema(
        _ serve: HookServe, _ reply: CLIBinaryHarness.Reply, words: [String], file: StaticString = #filePath, line: UInt = #line
    ) async throws {
        CLIEnvelope.assertValid(reply, file: file, line: line)
        let schema = try await serve.harness.run(["schema"])
        let commands = try XCTUnwrap(schema.result["commands"] as? [[String: Any]])
        let command = try XCTUnwrap(commands.first { ($0["words"] as? [String]) == words }, "\(words) in schema", file: file, line: line)
        let key = reply.ok ? "result" : "error"
        let body: Any = reply.json[key] ?? NSNull()
        ControlJSONSchemaCheck.assertValid(
            body, schema: try XCTUnwrap(command["\(key)Schema"] as? [String: Any]), file: file, line: line
        )
    }

    func decisions(_ reply: CLIBinaryHarness.Reply) -> [[String: Any]] {
        reply.result["decisions"] as? [[String: Any]] ?? []
    }

    /// Controller decisions in the audit log, oldest first.
    func audited(_ serve: HookServe) async throws -> [[String: Any]] {
        let reply = try await serve.harness.run(["audit"])
        let entries = reply.result["entries"] as? [[String: Any]] ?? []
        return entries.filter { $0["command"] as? String == "analytics autotune" && ($0["caller"] as? [String: Any])?["name"] as? String == "autotune" }
    }

    func targets(_ decision: [String: Any]?) -> [[String]] {
        (decision?["targets"] as? [[String: Any]] ?? []).map { [$0["key"] as? String ?? "", $0["from"] as? String ?? "", $0["to"] as? String ?? ""] }
    }

    func evidence(_ decision: [String: Any]?) -> [String: Double] {
        Dictionary(uniqueKeysWithValues: (decision?["evidence"] as? [[String: Any]] ?? []).compactMap { row in
            (row["metric"] as? String).flatMap { metric in self.number(row["value"]).map { (metric, $0) } }
        })
    }

    // MARK: Seeds, relative to the service's clock

    /// This Mac's snapshot, imported now: 40 Linux jobs queue 10 minutes at p90 while the host averages 20% busy, so
    /// diagnose advises one more Linux VM here (`settings set linux.count`), from the count the snapshot reports.
    func seedLinuxQueue(_ serve: HookServe, linuxCount: Int = 1, history: [JobRecord] = [], folder: URL) async throws {
        let seed = DiagnoseSeed.self
        let jobs = (0 ..< 40).map { index in
            Job(id: 5_000 + index, workflow: "CI", name: "unit", pool: .linux, created: seed.at(day: 1 + index % 4, hour: 10, minute: index), queue: 600)
        }
        try await writeLocal(
            folder, serve: serve, jobs: jobs, pools: [
                SnapshotPool(pool: "macOS", count: 1, maximum: 2, template: "mac-template"),
                SnapshotPool(pool: "linux", count: linuxCount, maximum: 12, template: "linux-template")
            ],
            history: history
        )
    }

    /// This Mac's snapshot, imported now: 30 macOS jobs on 3 vCPU / 4 GiB VMs peak at 20% CPU, so diagnose advises 2 vCPUs.
    func seedOversizedMac(_ serve: HookServe, folder: URL) async throws {
        let seed = DiagnoseSeed.self
        let jobs = (0 ..< 30).map { index in
            Job(
                id: 6_000 + index, workflow: "CI", name: "build", pool: .macOS, created: seed.at(day: 1 + index % 5, hour: 9, minute: index),
                queue: 5, cpu: [40, 50, 45, 60], vcpus: 3, memory: 4 * seed.gib, peakMemory: 2 * seed.gib
            )
        }
        try await writeLocal(
            folder, serve: serve, jobs: jobs, pools: [
                SnapshotPool(pool: "macOS", count: 1, maximum: 2, template: "mac-template"),
                SnapshotPool(pool: "linux", count: 1, maximum: 12, template: "linux-template")
            ],
            history: []
        )
    }

    private func writeLocal(_ folder: URL, serve: HookServe, jobs: [Job], pools: [SnapshotPool], history: [JobRecord]) async throws {
        let seed = DiagnoseSeed.self
        let local = seed.stored(
            FleetLedger.thisMac, host: "Example Mac", jobs: jobs.map { seed.snapshotJob($0, host: "Example Mac") },
            hours: seed.hours(host: "Example Mac", busy: [9: 20, 10: 20, 11: 20]), pools: pools, importedAt: now(serve)
        )
        try FileManager.default.removeItem(at: folder.appending(path: "job-history.json"), ignoringMissing: true)
        try await seed.write(folder, fleet: FleetLedger(hosts: [local.name: local]), jobs: history, cache: [])
    }

    /// Finished Linux jobs a runner of this Mac ran, one a minute from `start`, each queued `queue` seconds, as GitHub
    /// returns them to `history import`.
    func linuxJobs(
        from start: Date, count: Int, queue: Double, failures: Int = 0, conclusion: String = "failure", firstID: Int
    ) -> [GitHubWorkflowJob] {
        (0 ..< count).map { index in
            let created = start.addingTimeInterval(Double(index) * 60)
            return GitHubWorkflowJob(
                id: firstID + index, runID: firstID + index, runAttempt: 1, workflowName: "CI", status: "completed",
                conclusion: index < failures ? conclusion : "success", createdAt: created, startedAt: created.addingTimeInterval(queue),
                completedAt: created.addingTimeInterval(queue + 30), labels: ["self-hosted", "Linux"], runnerName: "linux-template-1"
            )
        }
    }

    /// Finished macOS jobs on the runner `runner` (a template's `<template>-1` by default naming), one a minute from `start`.
    func macJobs(from start: Date, count: Int, queue: Double, runner: String, firstID: Int) -> [GitHubWorkflowJob] {
        (0 ..< count).map { index in
            let created = start.addingTimeInterval(Double(index) * 60)
            return GitHubWorkflowJob(
                id: firstID + index, runID: firstID + index, runAttempt: 1, workflowName: "CI", status: "completed",
                conclusion: "success", createdAt: created, startedAt: created.addingTimeInterval(queue),
                completedAt: created.addingTimeInterval(queue + 30), labels: ["self-hosted", "macOS"], runnerName: runner
            )
        }
    }

    /// What GitHub answers to the `history import` a holdout judgement makes.
    func gitHubHas(_ serve: HookServe, _ jobs: [GitHubWorkflowJob]) {
        serve.world.historyClient.tokenError = nil
        serve.world.historyClient.jobs = jobs
    }
}

extension FileManager {
    func removeItem(at url: URL, ignoringMissing: Bool) throws {
        if fileExists(atPath: url.path) {
            try removeItem(at: url)
        }
    }
}
