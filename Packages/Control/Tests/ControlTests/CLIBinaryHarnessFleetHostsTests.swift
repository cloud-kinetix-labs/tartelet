import ControlProtocol
import Darwin
import Foundation
import HistoryDomain
import XCTest

/// Which Macs `analytics fleet` asks, and how it treats the ones it already holds, through the shipped `tartelet` binary.
@MainActor
final class CLIBinaryHarnessFleetHostsTests: XCTestCase {
    private var rig: SlotRig?
    private var peers: [ServedPeer] = []
    private var scratch: URL?

    override func tearDown() async throws {
        rig?.world.stopPools()
        rig?.stopServer()
        rig = nil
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
        return (rig, harness)
    }

    private func fleet(
        _ harness: CLIBinaryHarness, _ extra: [String] = [], file: StaticString = #filePath, line: UInt = #line
    ) async throws -> CLIBinaryHarness.Reply {
        let reply = try await harness.run(["analytics", "fleet"] + extra)
        CLIEnvelope.assertValid(reply, file: file, line: line)
        return reply
    }

    private func totals(_ reply: CLIBinaryHarness.Reply) -> [String: Any] {
        reply.result["totals"] as? [String: Any] ?? [:]
    }

    private func idleSeconds(_ reply: CLIBinaryHarness.Reply) throws -> Double {
        try XCTUnwrap((totals(reply)["idleSeconds"] as? NSNumber)?.doubleValue, reply.stdoutText)
    }

    func testAHostRemovedFromTheHostsFileLeavesTheFleet() async throws {
        let (rig, harness) = try await started()
        try await FleetHarness.seedLocalJob(rig, FleetHarness.job(101, hour: 10))
        let studio = try await FleetHarness.peer(name: "studio", host: "Studio Mac", jobs: [FleetHarness.job(202, hour: 14)])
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
            name: "studio", host: "Studio Mac", jobs: [FleetHarness.job(202, hour: 14)],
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
        try await FleetHarness.seedLocalJob(rig, FleetHarness.job(101, hour: 10))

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
        let studio = try await FleetHarness.peer(name: "studio", host: "Studio Mac", jobs: [FleetHarness.job(202, hour: 14)])
        peers.append(studio)
        scratch = try FleetHarness.configure(rig, hosts: ["local": studio], scratch: scratch)

        let reply = try await fleet(harness)
        XCTAssertEqual(reply.exit, 2, reply.stdoutText)
        XCTAssertEqual(reply.code, "hostsFile")
        XCTAssertTrue((reply.error?["message"] as? String ?? "").contains("local"), reply.stdoutText)
    }

    func testHostsAreAskedTogetherAndEachAskCarriesKeepaliveFlags() async throws {
        let (rig, harness) = try await started()
        let first = try await FleetHarness.peer(name: "first", host: "First Mac", jobs: [FleetHarness.job(201, hour: 11)])
        let second = try await FleetHarness.peer(name: "second", host: "Second Mac", jobs: [FleetHarness.job(202, hour: 12)])
        peers += [first, second]
        scratch = try FleetHarness.configure(rig, entries: [
            FleetEntry(name: "first", ssh: "fleet-first@127.0.0.1", socket: first.socket, behavior: .meet),
            FleetEntry(name: "second", ssh: "fleet-second@127.0.0.1", socket: second.socket, behavior: .meet)
        ], scratch: scratch)

        let reply = try await fleet(harness)
        XCTAssertEqual(reply.exit, 0, reply.stdoutText)
        let hosts = FleetHarness.hostsByName(reply.result)
        XCTAssertEqual(hosts["first"]?["status"] as? String, "ok", "each host was asked while the other was still being asked")
        XCTAssertEqual(hosts["second"]?["status"] as? String, "ok", reply.stdoutText)
        XCTAssertEqual(totals(reply)["jobCount"] as? Int, 2)
        let asks = FleetHarness.sshRuns(in: try XCTUnwrap(scratch)).filter { !$0.contains("-G") }
        XCTAssertEqual(asks.count, 2, asks.joined(separator: "\n"))
        for ask in asks {
            XCTAssertTrue(ask.contains("ServerAliveInterval=5") && ask.contains("ServerAliveCountMax=2"), ask)
        }
    }

    func testAHostThatNeverAnswersIsReportedUnreachableAtItsDeadline() async throws {
        let (rig, harness) = try await started()
        rig.world.fleetSource.deadline = 2
        let studio = try await FleetHarness.peer(name: "studio", host: "Studio Mac", jobs: [FleetHarness.job(202, hour: 14)])
        peers.append(studio)
        scratch = try FleetHarness.configure(rig, entries: [
            FleetEntry(name: "studio", ssh: "fleet-studio@127.0.0.1", socket: studio.socket),
            FleetEntry(name: "stuck", ssh: "fleet-stuck@127.0.0.1", behavior: .hang(seconds: 20))
        ], scratch: scratch)

        let begun = Date()
        let reply = try await harness.run(["analytics", "fleet"], environment: ["TARTELET_CONTROL_TIMEOUT": "15"])
        let elapsed = Date().timeIntervalSince(begun)
        CLIEnvelope.assertValid(reply)
        XCTAssertEqual(reply.exit, 0, reply.stdoutText)
        XCTAssertLessThan(elapsed, 12, "the stuck host is cut off at its deadline, not waited for")
        let hosts = FleetHarness.hostsByName(reply.result)
        XCTAssertEqual(hosts["stuck"]?["status"] as? String, "unreachable", reply.stdoutText)
        XCTAssertEqual(hosts["studio"]?["status"] as? String, "ok", reply.stdoutText)
        XCTAssertEqual(reply.result["partial"] as? Bool, true)
        XCTAssertEqual(totals(reply)["jobCount"] as? Int, 1, "the host that answered still counts")
    }

    func testWhereSSHActuallyConnectsDecidesWhetherAHostIsOnTheLocalNetwork() async throws {
        let (rig, harness) = try await started()
        let studio = try await FleetHarness.peer(name: "studio", host: "Studio Mac", jobs: [FleetHarness.job(202, hour: 14)])
        peers.append(studio)
        let socket = studio.socket
        scratch = try FleetHarness.configure(rig, entries: [
            FleetEntry(name: "lab", ssh: "lab-mac", socket: socket, config: ["hostname 192.168.1.5"]),
            FleetEntry(
                name: "jumped", ssh: "jumped.local", socket: socket,
                config: ["hostname jumped.local", "proxyjump gw.example.com"]
            ),
            FleetEntry(
                name: "scripted", ssh: "scripted.local", socket: socket,
                config: ["hostname scripted.local", "proxycommand nc %h %p"]
            ),
            FleetEntry(name: "elsewhere", ssh: "elsewhere.local", socket: socket, config: ["hostname 203.0.113.9"]),
            FleetEntry(name: "overlay", ssh: "overlay", socket: socket, config: ["hostname 100.64.0.9"]),
            FleetEntry(name: "silent", ssh: "silent", socket: socket, config: [])
        ], scratch: scratch)

        let reply = try await fleet(harness)
        XCTAssertEqual(reply.exit, 0, reply.stdoutText)
        let hosts = FleetHarness.hostsByName(reply.result)
        XCTAssertEqual(hosts["lab"]?["status"] as? String, "ok", "an ssh_config alias is judged by where it connects: \(reply.stdoutText)")
        for name in ["jumped", "scripted", "elsewhere", "overlay", "silent"] {
            XCTAssertEqual(hosts[name]?["status"] as? String, "nonLocal", "\(name): \(reply.stdoutText)")
        }
        let asks = FleetHarness.sshRuns(in: try XCTUnwrap(scratch)).filter { $0.contains("BatchMode") }
        XCTAssertEqual(asks.count, 1, "only the local destination is contacted: \(asks.joined(separator: "\n"))")
        XCTAssertTrue(asks.first?.contains("lab-mac") ?? false)
    }

    func testAHostCorrectedAfterBeingRefusedIsReportedForWhatItNowIs() async throws {
        let (rig, harness) = try await started()
        scratch = try FleetHarness.configure(rig, entries: [FleetEntry(name: "lab", ssh: "8.8.8.8")], scratch: scratch)
        let refused = try await fleet(harness)
        XCTAssertEqual(FleetHarness.hostsByName(refused.result)["lab"]?["status"] as? String, "nonLocal", refused.stdoutText)

        scratch = try FleetHarness.configure(
            rig, entries: [FleetEntry(name: "lab", ssh: "fleet-lab@127.0.0.1")], scratch: scratch
        )
        let corrected = try await fleet(harness)
        XCTAssertEqual(
            FleetHarness.hostsByName(corrected.result)["lab"]?["status"] as? String, "unreachable",
            "the Mac is down, no longer outside the network: \(corrected.stdoutText)"
        )
    }

    func testAPeerWhoseClockIsWrongIsNotStaleRightAfterAGoodFetch() async throws {
        let (rig, harness) = try await started()
        let studio = try await FleetHarness.peer(name: "studio", host: "Studio Mac", jobs: [FleetHarness.job(202, hour: 14)])
        peers.append(studio)
        scratch = try FleetHarness.configure(rig, entries: [
            FleetEntry(name: "studio", ssh: "fleet-studio@127.0.0.1", socket: studio.socket, behavior: .skewed)
        ], scratch: scratch)

        let reply = try await fleet(harness)
        XCTAssertEqual(FleetHarness.hostsByName(reply.result)["studio"]?["status"] as? String, "ok", reply.stdoutText)
        XCTAssertEqual(reply.result["partial"] as? Bool, false)
    }

    func testGroupsListEveryHostAndHourWithCapacityAndUtilizationOnlyWhereItIsKnown() async throws {
        let (rig, harness) = try await started()
        let studio = try await FleetHarness.peer(
            name: "studio", host: "Studio Mac", jobs: [FleetHarness.job(202, hour: 14)],
            hostSampleAt: FleetHarness.utcHour(3, minute: 5), startsTelemetry: false
        )
        peers.append(studio)
        scratch = try FleetHarness.configure(rig, hosts: ["studio": studio], scratch: scratch)

        func groups(_ key: String) async throws -> [[String: Any]] {
            let reply = try await fleet(harness, ["--group-by", key])
            XCTAssertEqual(reply.exit, 0, reply.stdoutText)
            return reply.result["groups"] as? [[String: Any]] ?? []
        }
        func idle(_ group: [String: Any]?) -> Double? {
            (group?["idleSeconds"] as? NSNumber)?.doubleValue
        }

        let byHost = try await groups("host")
        let idleMac = byHost.first { $0["host"] as? String == "Example Mac" }
        XCTAssertEqual(idleMac?["demand"] as? Int, 0, "a Mac that ran nothing still has a row")
        XCTAssertNotNil(idle(idleMac))

        let byHour = try await groups("hour")
        let quiet = byHour.first { $0["hour"] as? Int == 3 }
        XCTAssertEqual(quiet?["demand"] as? Int, 0, "an hour with capacity and no demand still has a row")
        XCTAssertEqual(idle(quiet), 5)
        XCTAssertEqual(byHour.first { $0["hour"] as? Int == 14 }?["demand"] as? Int, 1)

        let byRepo = try await groups("repo")
        XCTAssertFalse(byRepo.isEmpty)
        for group in byRepo {
            XCTAssertNil(idle(group), "idle time of the whole fleet is not this repository's: \(group)")
            XCTAssertTrue((group["utilization"] as? [String: Any] ?? [:]).values.allSatisfy { $0 is NSNull }, "\(group)")
        }
    }

    func testAMalformedHostsFileDoesNotWriteTheFleetStore() async throws {
        let (rig, harness) = try await started()
        try Data("{".utf8).write(to: rig.world.fleetHostsURL)

        let reply = try await fleet(harness)
        XCTAssertEqual(reply.exit, 2, reply.stdoutText)
        XCTAssertEqual(reply.code, "hostsFile")
        XCTAssertNil(rig.world.fleetStore.ledger, "a hosts file error leaves the fleet store unwritten")
    }

    func testTwoMacsWithTheSameNameStayDistinct() async throws {
        let (rig, harness) = try await started()
        try await FleetHarness.seedLocalJob(rig, FleetHarness.job(101, hour: 10))
        let studio = try await FleetHarness.peer(
            name: "studio", host: "Example Mac", jobs: [FleetHarness.job(202, hour: 14)],
            hostSampleAt: FleetHarness.utcHour(10, minute: 1), startsTelemetry: false
        )
        peers.append(studio)
        let idleOfThisMac = try idleSeconds(try await fleet(harness))
        scratch = try FleetHarness.configure(rig, hosts: ["studio": studio], scratch: scratch)

        let reply = try await fleet(harness)
        XCTAssertEqual(reply.exit, 0, reply.stdoutText)
        XCTAssertEqual(Set(FleetHarness.hostsByName(reply.result).keys), ["local", "studio"], reply.stdoutText)
        XCTAssertEqual(totals(reply)["jobCount"] as? Int, 2, reply.stdoutText)
        XCTAssertEqual(try idleSeconds(reply), idleOfThisMac + 5, "each Mac's hours count, even when the names match")
    }

    func testAReadFailureOfTheFleetStoreClearsAfterASuccessfulSave() async throws {
        let (rig, harness) = try await started()
        rig.world.fleetStore.loadFails = true
        let failed = try await fleet(harness)
        XCTAssertEqual(failed.exit, 0, failed.stdoutText)
        XCTAssertTrue(
            (failed.result["storageProblem"] as? String ?? "").contains("could not be read"), failed.stdoutText
        )

        rig.world.fleetStore.loadFails = false
        _ = try await fleet(harness)
        let recovered = try await fleet(harness)
        XCTAssertTrue(recovered.result["storageProblem"] is NSNull, recovered.stdoutText)
    }

    func testAFailedSaveOfTheFleetStoreIsReportedInTheReply() async throws {
        let (rig, harness) = try await started()
        rig.world.fleetStore.saveFails = true
        let reply = try await fleet(harness)
        XCTAssertEqual(reply.exit, 0, reply.stdoutText)
        XCTAssertTrue(
            (reply.result["storageProblem"] as? String ?? "").contains("could not be saved"), reply.stdoutText
        )

        rig.world.fleetStore.saveFails = false
        let recovered = try await fleet(harness)
        XCTAssertTrue(recovered.result["storageProblem"] is NSNull, recovered.stdoutText)
    }
}
