import ControlProtocol
import Darwin
import Foundation
import HistoryDomain
import XCTest

/// Which Macs `analytics fleet` asks, and how it treats the ones it already holds, through the shipped `tartelet` binary.
@MainActor
final class CLIBinaryHarnessFleetHostsTests: XCTestCase {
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
        rig.world.stopTelemetry()
        await rig.world.telemetry.load()
        rig.world.telemetry.record(HostTelemetrySample(
            date: FleetHarness.utcHour(9, minute: 30), host: "Example Mac",
            utilizationPercent: 40, idlePercent: 60, queueDepth: 0, jobRunning: false
        ))
        self.rig = rig
        let harness = CLIBinaryHarness(binary: binary, socketPath: rig.socket)
        self.harness = harness
        return (rig, harness)
    }

    private func fleet(
        _ harness: CLIBinaryHarness, _ extra: [String] = [], file: StaticString = #filePath, line: UInt = #line
    ) async throws -> CLIBinaryHarness.Reply {
        let reply = try await harness.run(["analytics", "fleet"] + extra)
        CLIEnvelope.assertValid(reply, file: file, line: line)
        return reply
    }

    private func job(_ id: Int, hour: Int, name: String = "build") -> PeerJob {
        let created = FleetHarness.utcHour(hour, minute: 0)
        return PeerJob(
            id: id, repository: "example-org/app", workflow: "CI", name: name, labels: ["tartelet"],
            runner: "mac-template-1", created: created, started: created.addingTimeInterval(10),
            completed: created.addingTimeInterval(40)
        )
    }

    private func totals(_ reply: CLIBinaryHarness.Reply) -> [String: Any] {
        reply.result["totals"] as? [String: Any] ?? [:]
    }

    private func idleSeconds(_ reply: CLIBinaryHarness.Reply) throws -> Double {
        try XCTUnwrap((totals(reply)["idleSeconds"] as? NSNumber)?.doubleValue, reply.stdoutText)
    }

    func testAHostRemovedFromTheHostsFileLeavesTheFleet() async throws {
        let (rig, harness) = try await started()
        try await FleetHarness.seedLocalJob(rig, job(101, hour: 10))
        let studio = try await FleetHarness.peer(name: "studio", host: "Studio Mac", jobs: [job(202, hour: 14)])
        peers.append(studio)
        scratch = try FleetHarness.configure(rig, hosts: ["studio": studio], scratch: scratch)

        let before = try await fleet(harness)
        XCTAssertEqual(totals(before)["jobCount"] as? Int, 2, before.stdoutText)
        XCTAssertEqual(Set(FleetHarness.hostsByName(before.result).keys), ["local", "studio"])

        studio.stop()
        peers.removeAll()
        scratch = try FleetHarness.configure(rig, hosts: [:], scratch: scratch)
        await rig.world.ageFleetSnapshots(by: 7_200)

        let after = try await fleet(harness)
        XCTAssertEqual(after.exit, 0, after.stdoutText)
        XCTAssertEqual(Set(FleetHarness.hostsByName(after.result).keys), ["local"], after.stdoutText)
        XCTAssertEqual(after.result["partial"] as? Bool, false, "a Mac nobody lists is not a missing host")
        XCTAssertEqual(totals(after)["jobCount"] as? Int, 1, "its jobs stop counting")
    }

    func testAMacReachedUnderTwoNamesCountsOnce() async throws {
        let (rig, harness) = try await started()
        let studio = try await FleetHarness.peer(
            name: "studio", host: "Studio Mac", jobs: [job(202, hour: 14)],
            hostSampleAt: FleetHarness.utcHour(10, minute: 1), startsTelemetry: false
        )
        peers.append(studio)
        let idleOfThisMac = try idleSeconds(try await fleet(harness))

        scratch = try FleetHarness.configure(rig, hosts: ["studio": studio], scratch: scratch)
        let single = try await fleet(harness)
        XCTAssertEqual(try idleSeconds(single), idleOfThisMac + 5, single.stdoutText)

        scratch = try FleetHarness.configure(rig, hosts: ["studio": studio, "studio-lan": studio], scratch: scratch)
        let both = try await fleet(harness)
        XCTAssertEqual(totals(both)["jobCount"] as? Int, 1, both.stdoutText)
        XCTAssertEqual(try idleSeconds(both), idleOfThisMac + 5, "the same hour is counted once")
        XCTAssertEqual(
            (totals(both)["utilization"] as? [String: Any])?["p50"] as? NSNumber,
            (totals(single)["utilization"] as? [String: Any])?["p50"] as? NSNumber
        )
    }

    func testThisMacListedInTheHostsFileIsNotAFleetHostOfItsOwn() async throws {
        let (rig, harness) = try await started()
        try await FleetHarness.seedLocalJob(rig, job(101, hour: 10))

        let alone = try await fleet(harness)
        let idle = try idleSeconds(alone)
        XCTAssertGreaterThan(idle, 0, alone.stdoutText)

        scratch = try FleetHarness.configure(
            rig, entries: [FleetEntry(name: "mine", ssh: "fleet-mine@127.0.0.1", socket: rig.socket)], scratch: scratch
        )
        let listed = try await fleet(harness)
        XCTAssertEqual(listed.exit, 0, listed.stdoutText)
        XCTAssertEqual(try idleSeconds(listed), idle, "idle time is counted once")
        XCTAssertEqual(totals(listed)["jobCount"] as? Int, 1)
        XCTAssertEqual(Set(FleetHarness.hostsByName(listed.result).keys), ["local"], listed.stdoutText)
    }

    func testAHostNamedLocalIsRefusedBecauseThatNameIsThisMac() async throws {
        let (rig, harness) = try await started()
        let studio = try await FleetHarness.peer(name: "studio", host: "Studio Mac", jobs: [job(202, hour: 14)])
        peers.append(studio)
        scratch = try FleetHarness.configure(rig, hosts: ["local": studio], scratch: scratch)

        let reply = try await fleet(harness)
        XCTAssertEqual(reply.exit, 2, reply.stdoutText)
        XCTAssertEqual(reply.code, "hostsFile")
        XCTAssertTrue((reply.error?["message"] as? String ?? "").contains("local"), reply.stdoutText)
    }
}
