import ControlData
import ControlProtocol
import Darwin
import Foundation
import HistoryDomain
import XCTest

/// `analytics diagnose` through the shipped `tartelet` binary, over stores seeded in a temporary folder.
@MainActor
final class CLIBinaryHarnessDiagnoseTests: XCTestCase {
    private static let types = [
        "vmRightSize", "poolRebalance", "timeOfDayShift", "redundantCI", "selectiveTests", "cacheKey", "preinstalledTemplate"
    ]
    private var served: [HookServe] = []
    private var folders: [URL] = []

    override func tearDown() async throws {
        for serve in served {
            serve.server.stop()
            unlink(serve.socket)
        }
        served = []
        for folder in folders {
            try? FileManager.default.removeItem(at: folder)
        }
        folders = []
        try await super.tearDown()
    }

    private func folder() -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(path: "diagnose-\(UUID().uuidString)")
        folders.append(folder)
        return folder
    }

    /// Serves the stores in `folder` without starting telemetry, so nothing but a command can write there.
    private func serve(_ folder: URL) async throws -> HookServe {
        let binary = try CLIBinaryHarness.requireBinary()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let world = World(historyDirectory: folder)
        world.configurePoolsReady()
        let socket = "/tmp/tt-dg-\(UUID().uuidString.prefix(8)).sock"
        let server = ControlServer(
            socketPath: socket, logger: SilentLogger(),
            stream: { request, write in await world.service.stream(request, write: write) },
            handle: { request in await world.service.handle(request) }
        )
        XCTAssertEqual(server.start(), .listening)
        let serve = HookServe(world: world, server: server, harness: CLIBinaryHarness(binary: binary, socketPath: socket), socket: socket)
        served.append(serve)
        return serve
    }

    private func diagnose(
        _ serve: HookServe, _ extra: [String] = [], home: URL? = nil, file: StaticString = #filePath, line: UInt = #line
    ) async throws -> CLIBinaryHarness.Reply {
        var environment: [String: String] = [:]
        if let home {
            environment["HOME"] = home.path
        }
        let reply = try await serve.harness.run(["analytics", "diagnose"] + extra, environment: environment)
        CLIEnvelope.assertValid(reply, file: file, line: line)
        let command = try await diagnoseSchema(serve)
        let key = reply.ok ? "result" : "error"
        let schema = try XCTUnwrap(command["\(key)Schema"] as? [String: Any], file: file, line: line)
        let body: Any = reply.json[key] ?? NSNull()
        ControlJSONSchemaCheck.assertValid(body, schema: schema, file: file, line: line)
        return reply
    }

    private func diagnoseSchema(_ serve: HookServe) async throws -> [String: Any] {
        let schema = try await serve.harness.run(["schema"])
        let commands = try XCTUnwrap(schema.result["commands"] as? [[String: Any]])
        return try XCTUnwrap(commands.first { ($0["words"] as? [String]) == ["analytics", "diagnose"] })
    }

    private func recommendations(_ reply: CLIBinaryHarness.Reply) -> [[String: Any]] {
        reply.result["recommendations"] as? [[String: Any]] ?? []
    }

    private func coverage(_ reply: CLIBinaryHarness.Reply) -> [String: [String: Any]] {
        let rows = reply.result["coverage"] as? [[String: Any]] ?? []
        return Dictionary(uniqueKeysWithValues: rows.compactMap { row in (row["type"] as? String).map { ($0, row) } })
    }

    private func first(_ reply: CLIBinaryHarness.Reply, type: String) throws -> [String: Any] {
        try XCTUnwrap(recommendations(reply).first { $0["type"] as? String == type }, "no \(type) in \(reply.stdoutText)")
    }

    private func number(_ value: Any?) -> Double? {
        (value as? NSNumber)?.doubleValue
    }

    func testRichFleetGivesRankedRecommendationsOfEveryKindWithEvidenceEstimatesAndApplyRoutes() async throws {
        let folder = folder()
        try await DiagnoseScenarios.rich(folder)
        let serve = try await serve(folder)

        let reply = try await diagnose(serve)
        XCTAssertEqual(reply.exit, 0, reply.stdoutText)
        XCTAssertEqual(reply.result["since"] as? String, "28d")
        let all = recommendations(reply)
        XCTAssertEqual(all.map { $0["rank"] as? Int }, Array(1 ... all.count).map { Optional($0) })
        let confidences = all.compactMap { number($0["confidence"]) }
        XCTAssertEqual(confidences, confidences.sorted(by: >), "ranked by confidence first")
        XCTAssertTrue(confidences.allSatisfy { $0 > 0 && $0 <= 1 })
        for type in Self.types {
            XCTAssertEqual(coverage(reply)[type]?["status"] as? String, "recommended", "\(type): \(reply.stdoutText)")
        }
        let hosts = Dictionary(uniqueKeysWithValues: (reply.result["hosts"] as? [[String: Any]] ?? []).compactMap { host in
            (host["name"] as? String).map { ($0, host) }
        })
        XCTAssertEqual(hosts["fleet-attic"]?["status"] as? String, "stale")
        XCTAssertEqual(hosts["fleet-attic"]?["used"] as? Bool, false)
        XCTAssertEqual(hosts["fleet-studio"]?["used"] as? Bool, true)
        XCTAssertFalse(reply.stdoutText.contains("Attic Mac"), "a stale host's jobs are not used")

        let size = try first(reply, type: "vmRightSize")
        XCTAssertEqual((size["target"] as? [String: Any])?["host"] as? String, "fleet-studio")
        XCTAssertEqual((size["target"] as? [String: Any])?["pool"] as? String, "macOS")
        let changes = Dictionary(uniqueKeysWithValues: (size["changes"] as? [[String: Any]] ?? []).compactMap { change in
            (change["name"] as? String).map { ($0, change) }
        })
        XCTAssertEqual(number(changes["vcpus"]?["from"]), 8)
        XCTAssertEqual(number(changes["vcpus"]?["to"]), 3)
        XCTAssertEqual(number(changes["memoryBytes"]?["to"]), Double(6 * DiagnoseSeed.gib))
        let usage = try XCTUnwrap(size["estimatedUtilizationChange"] as? [String: Any])
        XCTAssertEqual(usage["metric"] as? String, "vmCPUPeakPercent")
        XCTAssertEqual(number(usage["current"]), 18.8)
        XCTAssertEqual(number(usage["estimated"]), 50)
        XCTAssertTrue(size["estimatedQueueWaitChange"] is NSNull, "no defensible queue estimate for a size change")
        XCTAssertEqual((size["apply"] as? [String: Any])?["route"] as? String, "settings set")
        XCTAssertEqual((size["apply"] as? [String: Any])?["keys"] as? [String], ["macOS.template"])

        let pools = recommendations(reply).filter { $0["type"] as? String == "poolRebalance" }
        let byPool = Dictionary(uniqueKeysWithValues: pools.compactMap { rec in
            ((rec["target"] as? [String: Any])?["pool"] as? String).map { ($0, rec) }
        })
        let mix = try XCTUnwrap(byPool["macOS"]?["apply"] as? [String: Any])
        XCTAssertEqual(mix["route"] as? String, "allocation apply")
        XCTAssertEqual(mix["host"] as? String, "local")
        XCTAssertEqual(mix["command"] as? String, "tartelet allocation apply")
        let spread = try XCTUnwrap(byPool["linux"]?["apply"] as? [String: Any])
        XCTAssertEqual(spread["route"] as? String, "settings set")
        XCTAssertEqual(spread["host"] as? String, "fleet-studio")
        XCTAssertEqual(spread["command"] as? String, "tartelet settings set linux.count 2")
        let queue = try XCTUnwrap(byPool["linux"]?["estimatedQueueWaitChange"] as? [String: Any])
        XCTAssertEqual(number(queue["current"]), 300)
        XCTAssertEqual(number(queue["estimated"]), 240)
        XCTAssertEqual(number(queue["change"]), -60)

        let shift = try first(reply, type: "timeOfDayShift")
        XCTAssertEqual((shift["target"] as? [String: Any])?["workflow"] as? String, "Nightly")
        XCTAssertEqual((shift["target"] as? [String: Any])?["hours"] as? [Int], [14, 15])
        XCTAssertEqual((shift["changes"] as? [[String: Any]])?.first?["to"] as? String, "2,3,4")
        XCTAssertEqual((shift["apply"] as? [String: Any])?["route"] as? String, "workflow PR")

        XCTAssertEqual((try first(reply, type: "redundantCI")["target"] as? [String: Any])?["jobName"] as? String, "lint")
        XCTAssertEqual((try first(reply, type: "selectiveTests")["target"] as? [String: Any])?["repository"] as? String, DiagnoseSeed.app)
        XCTAssertEqual((try first(reply, type: "cacheKey")["target"] as? [String: Any])?["cacheKey"] as? String, "npm-run")
        let template = try first(reply, type: "preinstalledTemplate")
        XCTAssertEqual((template["target"] as? [String: Any])?["cacheKey"] as? String, "xcode-deps")
        XCTAssertEqual(number(template["estimatedSavedSeconds"]), 660)

        let listed = try await serve.harness.run(["settings", "get"])
        let keys = Set((listed.result["settings"] as? [String: Any] ?? [:]).keys)
        for rec in all {
            let apply = try XCTUnwrap(rec["apply"] as? [String: Any])
            let route = try XCTUnwrap(apply["route"] as? String)
            XCTAssertTrue(Set(apply["keys"] as? [String] ?? []).isSubset(of: keys), "every key is one settings get lists: \(apply)")
            if route == "workflow PR" {
                XCTAssertTrue(apply["command"] is NSNull)
            } else {
                XCTAssertTrue((apply["command"] as? String ?? "").hasPrefix("tartelet \(route)"), "\(apply)")
            }
            XCTAssertFalse((rec["evidence"] as? [[String: Any]] ?? []).isEmpty)
        }
    }

    func testMissingStaleAndThinDataWithholdEveryKindWithAReason() async throws {
        let empty = try await serve(folder())
        let none = try await diagnose(empty)
        XCTAssertEqual(none.exit, 0, none.stdoutText)
        XCTAssertTrue(recommendations(none).isEmpty)
        let expectedEmpty = [
            "vmRightSize": "noFleetData", "poolRebalance": "noFleetData", "timeOfDayShift": "noFleetData",
            "redundantCI": "noJobHistory", "selectiveTests": "noJobHistory", "cacheKey": "noHookData", "preinstalledTemplate": "noHookData"
        ]
        for (type, reason) in expectedEmpty {
            XCTAssertEqual(coverage(none)[type]?["status"] as? String, "withheld", type)
            XCTAssertEqual(coverage(none)[type]?["reason"] as? String, reason, type)
            XCTAssertFalse((coverage(none)[type]?["detail"] as? String ?? "").isEmpty)
        }

        let thinFolder = folder()
        try await DiagnoseScenarios.thin(thinFolder)
        let thin = try await diagnose(try await serve(thinFolder))
        XCTAssertEqual(thin.exit, 0, thin.stdoutText)
        XCTAssertTrue(recommendations(thin).isEmpty, thin.stdoutText)
        let expectedThin = [
            "vmRightSize": "noVMSpec", "poolRebalance": "noPoolCounts", "timeOfDayShift": "tooFewDays",
            "redundantCI": "tooFewJobs", "selectiveTests": "noTestData", "cacheKey": "tooFewReports", "preinstalledTemplate": "tooFewReports"
        ]
        for (type, reason) in expectedThin {
            XCTAssertEqual(coverage(thin)[type]?["reason"] as? String, reason, "\(type): \(thin.stdoutText)")
        }

        let staleOnly = try await diagnose(try await serve(thinFolder), ["--host", "fleet-attic"])
        XCTAssertEqual(coverage(staleOnly)["vmRightSize"]?["reason"] as? String, "staleFleetData")
        XCTAssertEqual(coverage(staleOnly)["redundantCI"]?["reason"] as? String, "localDataOnly")

        let corruptFolder = folder()
        try FileManager.default.createDirectory(at: corruptFolder, withIntermediateDirectories: true)
        try Data("not a fleet store".utf8).write(to: corruptFolder.appending(path: "fleet.json"))
        let corrupt = try await diagnose(try await serve(corruptFolder))
        XCTAssertEqual(corrupt.exit, 0, corrupt.stdoutText)
        XCTAssertNotNil(corrupt.result["storageProblem"] as? String)
        for type in ["vmRightSize", "poolRebalance", "timeOfDayShift"] {
            XCTAssertEqual(coverage(corrupt)[type]?["reason"] as? String, "fleetStoreUnreadable", type)
        }
    }

    func testAmpleHealthyDataGivesNoFindingForEveryKind() async throws {
        let folder = folder()
        try await DiagnoseScenarios.healthy(folder)
        let reply = try await diagnose(try await serve(folder))
        XCTAssertEqual(reply.exit, 0, reply.stdoutText)
        XCTAssertTrue(recommendations(reply).isEmpty, reply.stdoutText)
        for type in Self.types {
            XCTAssertEqual(coverage(reply)[type]?["status"] as? String, "noFinding", "\(type): \(reply.stdoutText)")
            XCTAssertTrue(coverage(reply)[type]?["reason"] is NSNull, type)
        }
    }

    func testSameStoresGiveByteIdenticalRepliesAcrossRunsAndServers() async throws {
        let folder = folder()
        try await DiagnoseScenarios.rich(folder)
        let first = try await serve(folder)
        let once = try await diagnose(first)
        let twice = try await diagnose(first)
        XCTAssertEqual(once.stdout, twice.stdout)

        let copy = self.folder()
        try FileManager.default.copyItem(at: folder, to: copy)
        let other = try await diagnose(try await serve(copy))
        XCTAssertEqual(once.stdout, other.stdout, "a second server over a copy of the same stores answers the same bytes")
        XCTAssertFalse(recommendations(once).isEmpty)
    }

    func testDiagnoseChangesNoStoreSettingPoolVMOrRepositoryAndAsksNoOtherMac() async throws {
        let folder = folder()
        try await DiagnoseScenarios.rich(folder)
        let serve = try await serve(folder)
        let world = serve.world
        world.settings.analyticsHookRepositories = DiagnoseSeed.app
        let pending = serve.world.hookInbox.appending(path: "pending.json")
        try Data(#"{"kind":"selective","repository":"example-org/app","jobID":5000,"outcome":"skipped"}"#.utf8).write(to: pending)
        let sshLog = folder.appending(path: "ssh.log")
        let ssh = folder.appending(path: "ssh")
        try "#!/bin/sh\necho \"$@\" >> '\(sshLog.path)'\nexit 255\n".write(to: ssh, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: ssh.path)
        world.fleetSSHExecutable = ssh.path
        let hostsFile = folder.appending(path: "hosts.json")
        try Data(#"{"hosts":{"fleet-studio":{"ssh":"admin@studio.local"}}}"#.utf8).write(to: hostsFile)
        world.fleetHostsURL = hostsFile

        let settingsBefore = try await serve.harness.run(["settings", "get"]).result
        let filesBefore = try tree(folder)
        let defaultsBefore = world.defaults.persistentDomain(forName: world.suiteName) as NSDictionary?
        let poolsBefore = [world.pools.fleet(.macOS).isStarted, world.pools.fleet(.linux).isStarted]
        let vmsBefore = (world.host.libraries.description, world.host.running.description, world.runners.events)
        let gitHubCalls = world.historyClient.calls

        for arguments in [[], ["--host", "fleet-studio"], ["--host", "local", "--since", "7d"]] {
            let reply = try await diagnose(serve, arguments)
            XCTAssertEqual(reply.exit, 0, reply.stdoutText)
        }

        XCTAssertEqual(try tree(folder), filesBefore, "no store, hook inbox file or other file in the folder changed")
        XCTAssertTrue(FileManager.default.fileExists(atPath: pending.path), "the hook inbox is not drained")
        let settingsAfter = try await serve.harness.run(["settings", "get"]).result
        XCTAssertEqual(settingsAfter as NSDictionary, settingsBefore as NSDictionary)
        XCTAssertEqual(world.defaults.persistentDomain(forName: world.suiteName) as NSDictionary?, defaultsBefore)
        XCTAssertEqual([world.pools.fleet(.macOS).isStarted, world.pools.fleet(.linux).isStarted], poolsBefore)
        XCTAssertEqual(world.host.libraries.description, vmsBefore.0)
        XCTAssertEqual(world.host.running.description, vmsBefore.1)
        XCTAssertEqual(world.runners.events, vmsBefore.2)
        XCTAssertEqual(world.historyClient.calls, gitHubCalls, "no GitHub call, so no repository or workflow is touched")
        XCTAssertFalse(FileManager.default.fileExists(atPath: sshLog.path), "no other Mac is asked")
        let schema = try await diagnoseSchema(serve)
        XCTAssertEqual(schema["writes"] as? Bool, false)
    }

    func testHostFiltersTheFleetStoreLocallyAndBadArgumentsExitTwo() async throws {
        let folder = folder()
        try await DiagnoseScenarios.rich(folder)
        let serve = try await serve(folder)
        let home = self.folder()
        try FileManager.default.createDirectory(at: home.appending(path: ".config/tartelet"), withIntermediateDirectories: true)
        try Data(#"{"hosts":{"fleet-studio":{"ssh":"nobody@192.0.2.1"}}}"#.utf8).write(to: home.appending(path: ".config/tartelet/hosts.json"))

        let studio = try await diagnose(serve, ["--host", "fleet-studio"], home: home)
        XCTAssertEqual(studio.exit, 0, studio.stdoutText)
        XCTAssertEqual(studio.result["host"] as? String, "fleet-studio")
        let types = Set(recommendations(studio).compactMap { $0["type"] as? String })
        XCTAssertEqual(types, ["vmRightSize", "poolRebalance"], studio.stdoutText)
        for rec in recommendations(studio) {
            XCTAssertEqual((rec["apply"] as? [String: Any])?["host"] as? String, "fleet-studio")
        }
        for type in ["redundantCI", "selectiveTests", "cacheKey", "preinstalledTemplate"] {
            XCTAssertEqual(coverage(studio)[type]?["reason"] as? String, "localDataOnly", type)
        }

        let unknown = try await diagnose(serve, ["--host", "fleet-nowhere"], home: home)
        XCTAssertEqual(unknown.exit, 2, unknown.stdoutText)
        XCTAssertEqual(unknown.code, "unknownHost")
        XCTAssertTrue((unknown.error?["message"] as? String ?? "").contains("fleet store"), "answered by this Mac, not ssh")

        let badSince = try await diagnose(serve, ["--since", "soon"])
        XCTAssertEqual(badSince.exit, 2, badSince.stdoutText)
        XCTAssertEqual(badSince.code, "invalidSince")
        let again = try await diagnose(serve, ["--since", "soon"])
        XCTAssertEqual(again.stdout, badSince.stdout)
    }

    private func tree(_ root: URL) throws -> [String: Data] {
        var files: [String: Data] = [:]
        let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey])
        while let url = walker?.nextObject() as? URL {
            if (try url.resourceValues(forKeys: [.isRegularFileKey])).isRegularFile == true {
                files[url.path.replacingOccurrences(of: root.path, with: "")] = try Data(contentsOf: url)
            }
        }
        return files
    }
}
