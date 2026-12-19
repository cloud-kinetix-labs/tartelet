import ControlData
import ControlProtocol
import Darwin
import Foundation
import GitHubDomain
import HistoryDomain
import VirtualMachineDomain
import XCTest

/// Multi-Mac fleet analytics through the shipped `tartelet` binary.
@MainActor
final class CLIBinaryHarnessFleetTests: XCTestCase {
    private var rig: SlotRig?
    private var harness: CLIBinaryHarness?
    private var peers: [ServedPeer] = []
    private var scratch: URL?

    override func tearDown() async throws {
        rig?.world.stopPools()
        rig?.stopServer()
        rig = nil
        harness = nil
        for peer in peers {
            peer.stop()
        }
        peers = []
        if let scratch {
            try? FileManager.default.removeItem(at: scratch)
        }
        scratch = nil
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
        _ harness: CLIBinaryHarness, _ arguments: [String], file: StaticString = #filePath, line: UInt = #line
    ) async throws -> CLIBinaryHarness.Reply {
        let reply = try await harness.run(arguments)
        CLIEnvelope.assertValid(reply, file: file, line: line)
        return reply
    }

    func testSnapshotExportsJobsSamplesAndHostWithoutSecrets() async throws {
        let (rig, harness) = try await started()
        rig.world.ssh[.macOS]?.password = "fleet-secret-NEVER-EXPORT"
        rig.world.gitHub.privateKey = Data("fleet-private-key-NEVER-EXPORT".utf8)
        let now = Date()
        try await FleetHarness.seedLocalJob(
            rig, PeerJob(
                id: 101, repository: "example-org/app", workflow: "CI", name: "build",
                labels: ["tartelet"], runner: "mac-template-1",
                created: now.addingTimeInterval(-80), started: now.addingTimeInterval(-70),
                completed: now.addingTimeInterval(-40)
            )
        )
        await rig.world.telemetry.load()
        rig.world.telemetry.record(JobTelemetrySample(
            date: now.addingTimeInterval(-60), host: "Example Mac", pool: .macOS, runner: "mac-template-1",
            jobID: 101, cpuPercent: 25, memoryUsedBytes: gib, vcpus: 3, memoryBytes: 4 * gib
        ))
        rig.world.telemetry.record(HostTelemetrySample(
            date: now.addingTimeInterval(-30), host: "Example Mac",
            utilizationPercent: 40, idlePercent: 60, queueDepth: 1, jobRunning: true
        ))

        let reply = try await run(harness, ["analytics", "snapshot"])
        XCTAssertEqual(reply.exit, 0, reply.stdoutText)
        XCTAssertEqual(reply.result["schema"] as? Int, 1)
        XCTAssertEqual(reply.result["host"] as? String, "Example Mac")
        XCTAssertFalse((reply.result["hostID"] as? String ?? "").isEmpty)
        XCTAssertNotNil(reply.result["exportedAt"] as? String)
        let jobs = try XCTUnwrap(reply.result["jobs"] as? [[String: Any]])
        XCTAssertEqual(jobs.count, 1)
        XCTAssertEqual(jobs[0]["jobID"] as? Int, 101)
        XCTAssertEqual(jobs[0]["repository"] as? String, "example-org/app")
        XCTAssertEqual(jobs[0]["host"] as? String, "Example Mac")
        XCTAssertEqual(jobs[0]["workflow"] as? String, "CI")
        XCTAssertEqual(jobs[0]["jobName"] as? String, "build")
        XCTAssertEqual(jobs[0]["runnerLabels"] as? [String], ["tartelet"])
        XCTAssertEqual((jobs[0]["queueWaitSeconds"] as? NSNumber)?.doubleValue, 10)
        XCTAssertEqual((jobs[0]["durationSeconds"] as? NSNumber)?.doubleValue, 30)
        XCTAssertFalse(reply.stdoutText.contains("fleet-secret-NEVER-EXPORT"))
        XCTAssertFalse(reply.stdoutText.contains("fleet-private-key-NEVER-EXPORT"))
        XCTAssertFalse(reply.stdoutText.lowercased().contains("password"))
        XCTAssertFalse(reply.stdoutText.lowercased().contains("privatekey"))
        XCTAssertFalse(reply.stdoutText.lowercased().contains("token"))
    }

    func testFleetImportsConfiguredHostsWithoutDuplicatingJobsMatchedByRepositoryAndJobID() async throws {
        let (rig, harness) = try await started()
        try await FleetHarness.seedLocalJob(
            rig, PeerJob(
                id: 101, repository: "example-org/app", workflow: "CI", name: "build",
                labels: ["tartelet"], runner: "mac-template-1",
                created: FleetHarness.utcHour(10, minute: 0),
                started: FleetHarness.utcHour(10, minute: 0).addingTimeInterval(10),
                completed: FleetHarness.utcHour(10, minute: 0).addingTimeInterval(40)
            )
        )
        let studio = try await FleetHarness.peer(
            name: "studio", host: "Studio Mac",
            jobs: [
                PeerJob(
                    id: 101, repository: "example-org/app", workflow: "CI", name: "build",
                    labels: ["tartelet"], runner: "mac-template-1",
                    created: FleetHarness.utcHour(10, minute: 0),
                    started: FleetHarness.utcHour(10, minute: 0).addingTimeInterval(10),
                    completed: FleetHarness.utcHour(10, minute: 0).addingTimeInterval(40)
                ),
                PeerJob(
                    id: 202, repository: "example-org/app", workflow: "Release", name: "ship",
                    labels: ["tartelet-linux"], runner: "linux-template-1",
                    created: FleetHarness.utcHour(14, minute: 5),
                    started: FleetHarness.utcHour(14, minute: 5).addingTimeInterval(50),
                    completed: FleetHarness.utcHour(14, minute: 5).addingTimeInterval(140)
                )
            ]
        )
        peers.append(studio)
        scratch = try FleetHarness.configure(rig, hosts: ["studio": studio], scratch: scratch)

        let first = try await run(harness, ["analytics", "fleet"])
        XCTAssertEqual(first.exit, 0, first.stdoutText)
        XCTAssertEqual(first.result["partial"] as? Bool, false)
        let totals = try XCTUnwrap(first.result["totals"] as? [String: Any])
        XCTAssertEqual(totals["jobCount"] as? Int, 2, "the same repository and job ID is one job")
        let queue = try XCTUnwrap(totals["queueWait"] as? [String: Any])
        XCTAssertEqual((queue["p50"] as? NSNumber)?.doubleValue, 10)
        XCTAssertEqual((queue["p90"] as? NSNumber)?.doubleValue, 50)
        XCTAssertEqual((queue["p95"] as? NSNumber)?.doubleValue, 50)
        XCTAssertEqual((queue["p99"] as? NSNumber)?.doubleValue, 50)
        let duration = try XCTUnwrap(totals["duration"] as? [String: Any])
        XCTAssertEqual((duration["p50"] as? NSNumber)?.doubleValue, 30)
        XCTAssertEqual((duration["p90"] as? NSNumber)?.doubleValue, 90)
        XCTAssertNotNil(totals["utilization"] as? [String: Any])
        XCTAssertNotNil(totals["idleSeconds"])
        let hosts = try XCTUnwrap(first.result["hosts"] as? [[String: Any]])
        XCTAssertEqual(Set(hosts.compactMap { $0["name"] as? String }), ["local", "studio"])
        for host in hosts {
            XCTAssertNotNil(host["lastSnapshotAt"] as? String)
            XCTAssertNotNil(host["coverage"] as? [String: Any])
            XCTAssertEqual(host["status"] as? String, "ok")
        }

        let second = try await run(harness, ["analytics", "fleet"])
        XCTAssertEqual(second.exit, 0, second.stdoutText)
        XCTAssertEqual((second.result["totals"] as? [String: Any])?["jobCount"] as? Int, 2, "re-import does not duplicate jobs")
    }

    func testFleetGroupsByRepositoryWorkflowJobNameRunnerLabelHostAndHour() async throws {
        let (rig, harness) = try await started()
        try await FleetHarness.seedLocalJob(
            rig, PeerJob(
                id: 101, repository: "example-org/app", workflow: "CI", name: "build",
                labels: ["tartelet"], runner: "mac-template-1",
                created: FleetHarness.utcHour(10, minute: 0),
                started: FleetHarness.utcHour(10, minute: 0).addingTimeInterval(10),
                completed: FleetHarness.utcHour(10, minute: 0).addingTimeInterval(40)
            )
        )
        let studio = try await FleetHarness.peer(
            name: "studio", host: "Studio Mac",
            jobs: [
                PeerJob(
                    id: 202, repository: "example-org/other", workflow: "Release", name: "ship",
                    labels: ["tartelet-linux"], runner: "linux-template-1",
                    created: FleetHarness.utcHour(14, minute: 5),
                    started: FleetHarness.utcHour(14, minute: 5).addingTimeInterval(50),
                    completed: FleetHarness.utcHour(14, minute: 5).addingTimeInterval(140)
                )
            ]
        )
        peers.append(studio)
        scratch = try FleetHarness.configure(rig, hosts: ["studio": studio], scratch: scratch)

        let grouped = try await run(harness, ["analytics", "fleet", "--group-by", "repo,workflow,job-name,runner-label,host,hour"])
        XCTAssertEqual(grouped.exit, 0, grouped.stdoutText)
        XCTAssertEqual(grouped.result["groupBy"] as? [String], ["repo", "workflow", "job-name", "runner-label", "host", "hour"])
        let groups = try XCTUnwrap(grouped.result["groups"] as? [[String: Any]])
        XCTAssertFalse(groups.isEmpty)
        let repos = Set(groups.compactMap { $0["repo"] as? String })
        XCTAssertEqual(repos, ["example-org/app", "example-org/other"])
        XCTAssertTrue(groups.contains { $0["workflow"] as? String == "CI" && $0["jobName"] as? String == "build" })
        XCTAssertTrue(groups.contains { $0["runnerLabel"] as? String == "tartelet-linux" })
        XCTAssertTrue(groups.contains { $0["host"] as? String == "Studio Mac" })
        XCTAssertTrue(groups.contains { ($0["hour"] as? Int) == 10 || ($0["hour"] as? Int) == 14 })
        for group in groups {
            XCTAssertNotNil(group["jobCount"] as? Int)
            XCTAssertNotNil(group["queueWait"] as? [String: Any])
            XCTAssertNotNil(group["duration"] as? [String: Any])
        }

        let hours = try await run(harness, ["analytics", "fleet", "--group-by", "hour"])
        XCTAssertEqual(hours.exit, 0, hours.stdoutText)
        let hourGroups = try XCTUnwrap(hours.result["groups"] as? [[String: Any]])
        let byHour = Dictionary(uniqueKeysWithValues: hourGroups.compactMap { group -> (Int, [String: Any])? in
            guard let hour = group["hour"] as? Int else {
                return nil
            }
            return (hour, group)
        })
        XCTAssertEqual(byHour[10]?["demand"] as? Int, 1)
        XCTAssertEqual(byHour[14]?["demand"] as? Int, 1)
        XCTAssertEqual(((byHour[10]?["queueWait"] as? [String: Any])?["p50"] as? NSNumber)?.doubleValue, 10)
        XCTAssertEqual(((byHour[14]?["queueWait"] as? [String: Any])?["p50"] as? NSNumber)?.doubleValue, 50)
        XCTAssertNotNil(byHour[10]?["utilization"] as? [String: Any])
        XCTAssertNotNil(byHour[10]?["idleSeconds"])
    }

    func testUnreachableAndStaleHostsAreReportedAndPartialFleetIsLabelled() async throws {
        let (rig, harness) = try await started()
        let now = Date()
        try await FleetHarness.seedLocalJob(
            rig, PeerJob(
                id: 101, repository: "example-org/app", workflow: "CI", name: "build",
                labels: ["tartelet"], runner: "mac-template-1",
                created: now.addingTimeInterval(-80), started: now.addingTimeInterval(-70),
                completed: now.addingTimeInterval(-40)
            )
        )
        let studio = try await FleetHarness.peer(
            name: "studio", host: "Studio Mac",
            jobs: [
                PeerJob(
                    id: 202, repository: "example-org/app", workflow: "CI", name: "test",
                    labels: ["tartelet"], runner: "mac-template-1",
                    created: now.addingTimeInterval(-90), started: now.addingTimeInterval(-40),
                    completed: now.addingTimeInterval(-10)
                )
            ]
        )
        peers.append(studio)
        scratch = try FleetHarness.configure(rig, hosts: ["studio": studio, "lab": nil], scratch: scratch)

        let mixed = try await run(harness, ["analytics", "fleet"])
        XCTAssertEqual(mixed.exit, 0, mixed.stdoutText)
        XCTAssertEqual(mixed.result["partial"] as? Bool, true)
        let hosts = try XCTUnwrap(mixed.result["hosts"] as? [[String: Any]])
        let byName = Dictionary(uniqueKeysWithValues: hosts.compactMap { host -> (String, [String: Any])? in
            guard let name = host["name"] as? String else {
                return nil
            }
            return (name, host)
        })
        XCTAssertEqual(byName["lab"]?["status"] as? String, "unreachable")
        XCTAssertEqual((mixed.result["totals"] as? [String: Any])?["jobCount"] as? Int, 2)

        studio.stop()
        peers.removeAll { $0 === studio }
        await rig.world.ageFleetSnapshots(by: 7_200)

        let stale = try await run(harness, ["analytics", "fleet"])
        XCTAssertEqual(stale.exit, 0, stale.stdoutText)
        XCTAssertEqual(stale.result["partial"] as? Bool, true)
        let staleHosts = try XCTUnwrap(stale.result["hosts"] as? [[String: Any]])
        let staleByName = Dictionary(uniqueKeysWithValues: staleHosts.compactMap { host -> (String, [String: Any])? in
            guard let name = host["name"] as? String else {
                return nil
            }
            return (name, host)
        })
        XCTAssertEqual(staleByName["studio"]?["status"] as? String, "unreachableAndStale")
        XCTAssertNotNil(staleByName["studio"]?["lastSnapshotAt"] as? String)
        XCTAssertEqual((stale.result["totals"] as? [String: Any])?["jobCount"] as? Int, 2, "last snapshot is kept, not dropped")
    }

    func testFleetRefusesAHostOutsideTheLocalNetwork() async throws {
        let (rig, harness) = try await started()
        scratch = try FleetHarness.configure(rig, hosts: [:], extra: ["wan": "8.8.8.8"], scratch: scratch)
        let reply = try await run(harness, ["analytics", "fleet"])
        XCTAssertEqual(reply.exit, 0, reply.stdoutText)
        XCTAssertEqual(reply.result["partial"] as? Bool, true)
        let hosts = try XCTUnwrap(reply.result["hosts"] as? [[String: Any]])
        let wan = try XCTUnwrap(hosts.first { $0["name"] as? String == "wan" })
        XCTAssertEqual(wan["status"] as? String, "nonLocal")
        XCTAssertFalse(reply.stdoutText.contains("8.8.8.8") && reply.stdoutText.contains("snapshot"), "a public host is not contacted")
    }

    func testFleetErrorsAreDeterministicAndSchemaDescribesTheCommands() async throws {
        let binary = try CLIBinaryHarness.requireBinary()
        let missing = CLIBinaryHarness(binary: binary, socketPath: "/tmp/tt-fl-missing-\(UUID().uuidString.prefix(8)).sock")
        for arguments in [["analytics", "snapshot"], ["analytics", "fleet"]] {
            let reply = try await missing.run(arguments)
            CLIEnvelope.assertValid(reply)
            XCTAssertEqual(reply.exit, 69, arguments.joined(separator: " "))
        }

        let schema = try await CLIBinaryHarness(binary: binary).run(["schema"], socketPath: .some(nil))
        CLIEnvelope.assertValid(schema)
        let commands = try XCTUnwrap(schema.result["commands"] as? [[String: Any]])
        let byName = Dictionary(uniqueKeysWithValues: commands.compactMap { command -> (String, [String: Any])? in
            guard let name = (command["words"] as? [String])?.joined(separator: " ") else {
                return nil
            }
            return (name, command)
        })
        let snapshot = try XCTUnwrap(byName["analytics snapshot"])
        XCTAssertEqual(snapshot["writes"] as? Bool, false)
        XCTAssertTrue((snapshot["details"] as? String ?? "").contains("schema"))
        let fleet = try XCTUnwrap(byName["analytics fleet"])
        let flags = Set((fleet["flags"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String })
        XCTAssertTrue(flags.contains("--group-by"))
        XCTAssertTrue((fleet["details"] as? String ?? "").localizedCaseInsensitiveContains("local network"))

        let (rig, harness) = try await started()
        let now = Date()
        try await FleetHarness.seedLocalJob(
            rig, PeerJob(
                id: 101, repository: "example-org/app", workflow: "CI", name: "build",
                labels: ["tartelet"], runner: "mac-template-1",
                created: now.addingTimeInterval(-80), started: now.addingTimeInterval(-70),
                completed: now.addingTimeInterval(-40)
            )
        )
        let bad = try await run(harness, ["analytics", "fleet", "--group-by", "planet"])
        XCTAssertEqual(bad.exit, 2, bad.stdoutText)
        XCTAssertEqual(bad.code, "invalidGroupBy")

        for (arguments, name) in [
            (["analytics", "snapshot"], "analytics snapshot"),
            (["analytics", "fleet"], "analytics fleet"),
            (["analytics", "fleet", "--group-by", "planet"], "analytics fleet")
        ] as [([String], String)] {
            let reply = try await harness.run(arguments)
            CLIEnvelope.assertValid(reply)
            let command = try XCTUnwrap(byName[name])
            if reply.ok {
                ControlJSONSchemaCheck.assertValid(reply.json["result"] as Any, schema: try XCTUnwrap(command["resultSchema"] as? [String: Any]))
            } else {
                ControlJSONSchemaCheck.assertValid(reply.json["error"] as Any, schema: try XCTUnwrap(command["errorSchema"] as? [String: Any]))
            }
        }
    }
}
