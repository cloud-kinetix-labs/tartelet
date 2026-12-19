import ControlData
import ControlProtocol
import Darwin
import Foundation
import GitHubDomain
import HistoryDomain
import VirtualMachineDomain
import XCTest

/// Continuous job and host telemetry through the shipped `tartelet` binary.
@MainActor
final class CLIBinaryHarnessAnalyticsTests: XCTestCase {
    private var rig: SlotRig?
    private var harness: CLIBinaryHarness?

    override func tearDown() async throws {
        rig?.world.stopPools()
        rig?.stopServer()
        rig = nil
        harness = nil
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

    func testAnalyticsJobReportsPercentilesPeaksTotalsOOMAndSeries() async throws {
        let (rig, harness) = try await started()
        try await importJob(rig, id: 11, runner: "mac-template-1", status: "completed")
        await rig.world.history.load()
        await rig.world.telemetry.load()
        let start = Date().addingTimeInterval(-20)
        for (index, cpu) in [10.0, 20.0, 30.0, 40.0].enumerated() {
            rig.world.telemetry.record(JobTelemetrySample(
                date: start.addingTimeInterval(Double(index) * 5),
                host: "Example Mac",
                pool: .macOS,
                runner: "mac-template-1",
                jobID: 11,
                cpuPercent: cpu,
                memoryUsedBytes: UInt64(index + 1) * gib,
                swapUsedBytes: gib,
                diskReadBytes: 100,
                diskWriteBytes: 200,
                networkRxBytes: index == 3 ? nil : 30,
                networkTxBytes: index == 3 ? nil : 40,
                outOfMemory: index == 2,
                vcpus: 3,
                memoryBytes: 4 * gib
            ))
        }

        let summary = try await run(harness, ["analytics", "job", "11"])
        XCTAssertEqual(summary.exit, 0, summary.stdoutText)
        XCTAssertEqual(summary.result["jobID"] as? Int, 11)
        XCTAssertEqual(summary.result["sampleCount"] as? Int, 4)
        XCTAssertEqual(summary.result["runner"] as? String, "mac-template-1")
        XCTAssertEqual(summary.result["pool"] as? String, "macOS")
        let cpu = try XCTUnwrap(summary.result["cpu"] as? [String: Any])
        XCTAssertEqual((cpu["p50"] as? NSNumber)?.doubleValue, 20)
        XCTAssertEqual((cpu["p90"] as? NSNumber)?.doubleValue, 40)
        XCTAssertEqual((cpu["p95"] as? NSNumber)?.doubleValue, 40)
        XCTAssertEqual((cpu["p99"] as? NSNumber)?.doubleValue, 40)
        XCTAssertEqual((summary.result["peakMemoryBytes"] as? NSNumber)?.uint64Value, 4 * gib)
        XCTAssertEqual((summary.result["diskReadBytes"] as? NSNumber)?.uint64Value, 400)
        XCTAssertEqual((summary.result["diskWriteBytes"] as? NSNumber)?.uint64Value, 800)
        XCTAssertEqual((summary.result["networkRxBytes"] as? NSNumber)?.uint64Value, 90)
        XCTAssertEqual((summary.result["networkTxBytes"] as? NSNumber)?.uint64Value, 120)
        let oom = try XCTUnwrap(summary.result["outOfMemoryEvents"] as? [[String: Any]])
        XCTAssertEqual(oom.count, 1)
        let vm = try XCTUnwrap(summary.result["vm"] as? [String: Any])
        XCTAssertEqual(vm["vcpus"] as? Int, 3)
        XCTAssertEqual((vm["memoryBytes"] as? NSNumber)?.uint64Value, 4 * gib)
        XCTAssertNil(summary.result["series"], "series is added only with --series")
        XCTAssertGreaterThan((summary.result["coverage"] as? NSNumber)?.doubleValue ?? 0, 0)

        let series = try await run(harness, ["analytics", "job", "11", "--series"])
        XCTAssertEqual(series.exit, 0, series.stdoutText)
        let samples = try XCTUnwrap(series.result["series"] as? [[String: Any]])
        XCTAssertEqual(samples.count, 4)
        XCTAssertTrue(samples[3]["networkRxBytes"] is NSNull, "a missing metric is null, not zero")
        XCTAssertEqual((samples[0]["cpuPercent"] as? NSNumber)?.doubleValue, 10)
    }

    func testAnalyticsJobReportsUnavailableMetricsAsNull() async throws {
        let (rig, harness) = try await started()
        try await importJob(rig, id: 12, runner: "mac-template-1", status: "completed")
        await rig.world.telemetry.load()
        rig.world.telemetry.record(JobTelemetrySample(
            date: Date(), host: "Example Mac", pool: .macOS, runner: "mac-template-1", jobID: 12,
            cpuPercent: nil, memoryUsedBytes: nil, swapUsedBytes: nil,
            diskReadBytes: nil, diskWriteBytes: nil, networkRxBytes: nil, networkTxBytes: nil,
            vcpus: 3, memoryBytes: 4 * gib
        ))
        let reply = try await run(harness, ["analytics", "job", "12"])
        XCTAssertEqual(reply.exit, 0, reply.stdoutText)
        let cpu = try XCTUnwrap(reply.result["cpu"] as? [String: Any])
        XCTAssertTrue(cpu["p50"] is NSNull)
        XCTAssertTrue(reply.result["peakMemoryBytes"] is NSNull)
        XCTAssertTrue(reply.result["diskReadBytes"] is NSNull)
        XCTAssertTrue(reply.result["networkRxBytes"] is NSNull)
    }

    func testAnalyticsHostSummarisesIdleUtilizationAndQueueDepthIncludingNoJob() async throws {
        let (rig, harness) = try await started()
        try await waitUntil {
            let reply = try? await harness.run(["analytics", "host", "--since", "1h"])
            return (reply?.result["sampleCount"] as? Int ?? 0) >= 1
        }
        let idle = try await run(harness, ["analytics", "host", "--since", "1h"])
        XCTAssertEqual(idle.exit, 0, idle.stdoutText)
        XCTAssertGreaterThan(idle.result["sampleCount"] as? Int ?? 0, 0)
        let series = try XCTUnwrap(idle.result["series"] as? [[String: Any]])
        XCTAssertFalse(series.isEmpty)
        XCTAssertEqual(series.last?["jobRunning"] as? Bool, false)
        XCTAssertEqual((series.last?["utilization"] as? NSNumber)?.doubleValue, 40)
        XCTAssertEqual((series.last?["idle"] as? NSNumber)?.doubleValue, 60)
        XCTAssertNotNil(idle.result["idleSeconds"])
        XCTAssertNotNil(idle.result["utilization"] as? [String: Any])
        XCTAssertNotNil(idle.result["queueDepth"] as? [String: Any])

        let startedPools = try await run(harness, ["pool", "start"])
        XCTAssertEqual(startedPools.exit, 0, startedPools.stdoutText)
        try await waitUntil { !rig.world.runners.running.isEmpty }
        try await waitUntil {
            let reply = try? await harness.run(["analytics", "host", "--since", "1h"])
            let series = reply?.result["series"] as? [[String: Any]] ?? []
            return series.contains { $0["jobRunning"] as? Bool == true }
        }
        let busy = try await run(harness, ["analytics", "host"])
        XCTAssertEqual(busy.exit, 0, busy.stdoutText)
        XCTAssertEqual(busy.result["since"] as? String, "1h")
    }

    func testSamplingRecordsJobSamplesWhileARunnerExecutes() async throws {
        let (rig, harness) = try await started()
        try await importJob(rig, id: 21, runner: "mac-template-1", status: "in_progress")
        let startedPools = try await run(harness, ["pool", "start"])
        XCTAssertEqual(startedPools.exit, 0, startedPools.stdoutText)
        try await waitUntil { rig.world.runners.running.contains("mac-template-1") }
        try await waitUntil(timeout: 8) {
            let reply = try? await harness.run(["analytics", "job", "21"])
            return reply?.ok == true && (reply?.result["sampleCount"] as? Int ?? 0) >= 1
        }
        let reply = try await run(harness, ["analytics", "job", "21", "--series"])
        XCTAssertEqual(reply.exit, 0, reply.stdoutText)
        XCTAssertEqual(reply.result["runner"] as? String, "mac-template-1")
        XCTAssertEqual((reply.result["vm"] as? [String: Any])?["vcpus"] as? Int, 3)
        let samples = try XCTUnwrap(reply.result["series"] as? [[String: Any]])
        XCTAssertFalse(samples.isEmpty)
        XCTAssertEqual((samples.last?["cpuPercent"] as? NSNumber)?.doubleValue, 25)
        XCTAssertFalse(reply.stdoutText.contains("secret"), "samples store no credentials")
    }

    func testUnknownJobNoSamplesAndBadSinceAreStructuredErrors() async throws {
        let (rig, harness) = try await started()
        try await importJob(rig, id: 31, runner: "mac-template-1", status: "completed")

        let unknown = try await run(harness, ["analytics", "job", "999999"])
        XCTAssertEqual(unknown.exit, 2, unknown.stdoutText)
        XCTAssertEqual(unknown.code, "notFound")

        let empty = try await run(harness, ["analytics", "job", "31"])
        XCTAssertEqual(empty.exit, 1, empty.stdoutText)
        XCTAssertEqual(empty.code, "noSamples")

        let bad = try await run(harness, ["analytics", "host", "--since", "nope"])
        XCTAssertEqual(bad.exit, 2, bad.stdoutText)
        XCTAssertEqual(bad.code, "invalidSince")

        let nameless = try await run(harness, ["analytics", "job", "abc"])
        XCTAssertEqual(nameless.exit, 2, nameless.stdoutText)
    }

    func testAnalyticsCommandsAreReadOnlyAndChangeNothing() async throws {
        let (rig, harness) = try await started()
        try await importJob(rig, id: 41, runner: "mac-template-1", status: "completed")
        await rig.world.telemetry.load()
        rig.world.telemetry.record(JobTelemetrySample(
            date: Date(), host: "Example Mac", pool: .macOS, runner: "mac-template-1", jobID: 41,
            cpuPercent: 15, memoryUsedBytes: gib, vcpus: 3, memoryBytes: 4 * gib
        ))
        let before = try await run(harness, ["settings", "get"])
        let beforeSettings = try XCTUnwrap(before.result["settings"] as? [String: Any])
        let historySaves = rig.world.historyStore.saves

        let job = try await run(harness, ["analytics", "job", "41"])
        XCTAssertEqual(job.exit, 0, job.stdoutText)
        let host = try await run(harness, ["analytics", "host", "--since", "1h"])
        XCTAssertEqual(host.exit, 0, host.stdoutText)

        let after = try await run(harness, ["settings", "get"])
        XCTAssertEqual(after.result["settings"] as? [String: Any] as NSDictionary?, beforeSettings as NSDictionary)
        XCTAssertEqual(rig.world.settings[pool: .macOS, \.numberOfVirtualMachines], 1)
        XCTAssertFalse(rig.world.pools.isAnyStarted)
        _ = historySaves
    }

    func testSamplesSurviveARestartWithinTheRetentionBound() async throws {
        let binary = try CLIBinaryHarness.requireBinary()
        let folder = FileManager.default.temporaryDirectory.appending(path: "analytics-restart-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        func serve() async throws -> ServedAnalytics {
            let world = World(historyDirectory: folder)
            world.configurePoolsReady()
            world.historyClient.tokenError = nil
            let socket = "/tmp/tt-an-\(UUID().uuidString.prefix(8)).sock"
            let server = ControlServer(
                socketPath: socket, logger: SilentLogger(),
                stream: { request, write in await world.service.stream(request, write: write) },
                handle: { request in await world.service.handle(request) }
            )
            XCTAssertEqual(server.start(), .listening)
            world.startTelemetry()
            return ServedAnalytics(
                world: world, server: server, harness: CLIBinaryHarness(binary: binary, socketPath: socket), socket: socket
            )
        }

        let first = try await serve()
        try await importJob(world: first.world, id: 51, runner: "mac-template-1", status: "completed")
        await first.world.telemetry.load()
        first.world.telemetry.record(JobTelemetrySample(
            date: Date(), host: "Example Mac", pool: .macOS, runner: "mac-template-1", jobID: 51,
            cpuPercent: 33, memoryUsedBytes: 2 * gib, diskReadBytes: 5, diskWriteBytes: 6,
            networkRxBytes: 7, networkTxBytes: 8, vcpus: 3, memoryBytes: 4 * gib
        ))
        // Saves are asynchronous. `telemetry.json` can appear from the first load before the job
        // or the recorded sample is on disk, so wait until both files hold job 51.
        try await waitUntil {
            storedJSON(folder, named: "job-history.json", array: "jobs", contains: 51)
                && storedJSON(folder, named: "telemetry.json", array: "jobSamples", contains: 51)
        }
        first.world.stopTelemetry()
        first.server.stop()
        unlink(first.socket)

        let second = try await serve()
        defer {
            second.world.stopTelemetry()
            second.server.stop()
            unlink(second.socket)
        }
        let reply = try await second.harness.run(["analytics", "job", "51"])
        CLIEnvelope.assertValid(reply)
        XCTAssertEqual(reply.exit, 0, reply.stdoutText)
        XCTAssertEqual(reply.result["sampleCount"] as? Int, 1)
        XCTAssertEqual((reply.result["cpu"] as? [String: Any]).flatMap { ($0["p50"] as? NSNumber)?.doubleValue }, 33)
        let host = try await second.harness.run(["analytics", "host", "--since", "1h"])
        CLIEnvelope.assertValid(host)
        XCTAssertEqual(host.exit, 0, host.stdoutText)
    }

    func testAnalyticsExit69WhenTheAppIsClosedAndSchemaDescribesThem() async throws {
        let binary = try CLIBinaryHarness.requireBinary()
        let missing = CLIBinaryHarness(binary: binary, socketPath: "/tmp/tt-an-missing-\(UUID().uuidString.prefix(8)).sock")
        for arguments in [["analytics", "job", "11"], ["analytics", "host"]] {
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
        let job = try XCTUnwrap(byName["analytics job"])
        XCTAssertEqual(job["writes"] as? Bool, false)
        XCTAssertEqual((job["arguments"] as? [String]), ["JOB"])
        let jobFlags = Set((job["flags"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String })
        XCTAssertTrue(jobFlags.contains("--series"))
        XCTAssertTrue((job["details"] as? String ?? "").contains("5 seconds"))
        XCTAssertTrue((job["details"] as? String ?? "").contains("28 days"))
        let host = try XCTUnwrap(byName["analytics host"])
        let hostFlags = Set((host["flags"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String })
        XCTAssertTrue(hostFlags.contains("--since"))
        XCTAssertEqual(host["writes"] as? Bool, false)

        let (rig, harness) = try await started()
        try await importJob(rig, id: 61, runner: "mac-template-1", status: "completed")
        await rig.world.telemetry.load()
        rig.world.telemetry.record(JobTelemetrySample(
            date: Date(), host: "Example Mac", pool: .macOS, runner: "mac-template-1", jobID: 61,
            cpuPercent: 12, memoryUsedBytes: gib, vcpus: 3, memoryBytes: 4 * gib
        ))
        for (arguments, name) in [
            (["analytics", "job", "61"], "analytics job"),
            (["analytics", "job", "61", "--series"], "analytics job"),
            (["analytics", "job", "404"], "analytics job"),
            (["analytics", "host", "--since", "1h"], "analytics host"),
            (["analytics", "host", "--since", "nope"], "analytics host")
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

    private func importJob(_ rig: SlotRig, id: Int, runner: String, status: String) async throws {
        try await importJob(world: rig.world, id: id, runner: runner, status: status)
    }

    private func importJob(world: World, id: Int, runner: String, status: String) async throws {
        world.historyClient.tokenError = nil
        let now = Date()
        world.historyClient.jobs = [
            GitHubWorkflowJob(
                id: id, runID: id, runAttempt: 1, workflowName: "CI", status: status,
                conclusion: status == "completed" ? "success" : nil,
                createdAt: now.addingTimeInterval(-60), startedAt: now.addingTimeInterval(-50),
                completedAt: status == "completed" ? now.addingTimeInterval(-5) : nil,
                labels: ["tartelet"], runnerName: runner
            )
        ]
        let imported = await world.service.handle(ControlRequest(argv: ["history", "import"]))
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: imported) as? [String: Any])
        XCTAssertEqual(json["ok"] as? Bool, true, String(bytes: imported, encoding: .utf8) ?? "")
    }
}

private func storedJSON(_ folder: URL, named file: String, array: String, contains jobID: Int) -> Bool {
    guard
        let data = try? Data(contentsOf: folder.appending(path: file)),
        let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
        let rows = json[array] as? [[String: Any]]
    else {
        return false
    }
    return rows.contains { ($0["jobID"] as? NSNumber)?.intValue == jobID }
}

private struct ServedAnalytics {
    var world: World
    var server: ControlServer
    var harness: CLIBinaryHarness
    var socket: String
}

private extension XCTestCase {
    func waitUntil(timeout: TimeInterval = 5, file: StaticString = #filePath, line: UInt = #line, _ condition: @escaping () async -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if await condition() {
                return
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTFail("condition not met", file: file, line: line)
    }
}
