import ControlData
import ControlProtocol
import Darwin
import Foundation
import GitHubDomain
import HistoryDomain
import VirtualMachineDomain
import XCTest

/// What the cache and selective-execution hook harness tests share: a served rig, the real binary, and report builders.
@MainActor
class HookHarnessTestCase: XCTestCase {
    var rig: SlotRig?
    var harness: CLIBinaryHarness?

    override func tearDown() async throws {
        rig?.world.stopPools()
        rig?.stopServer()
        rig = nil
        harness = nil
        try await super.tearDown()
    }

    func started() async throws -> (SlotRig, CLIBinaryHarness) {
        let binary = try CLIBinaryHarness.requireBinary()
        let rig = try await SlotRig()
        rig.world.configurePoolsReady()
        rig.startServer()
        self.rig = rig
        let harness = CLIBinaryHarness(binary: binary, socketPath: rig.socket)
        self.harness = harness
        return (rig, harness)
    }

    func run(
        _ harness: CLIBinaryHarness, _ arguments: [String], stdin: Data? = nil,
        file: StaticString = #filePath, line: UInt = #line
    ) async throws -> CLIBinaryHarness.Reply {
        let reply = try await harness.run(arguments, stdin: stdin)
        CLIEnvelope.assertValid(reply, file: file, line: line)
        return reply
    }

    func inboxReport(key: String) -> Data {
        Data("""
            {"kind":"cache","repository":"example-org/app","jobID":81,"key":"\(key)","result":"partial",\
            "sizeBytes":8,"restoreSeconds":2,"saveSeconds":0,"persistent":false,"step":2}
            """.utf8)
    }

    func serveHooks(folder: URL) async throws -> HookServe {
        let binary = try CLIBinaryHarness.requireBinary()
        let world = World(historyDirectory: folder)
        world.configurePoolsReady()
        let socket = "\(testDirectory.path)/tt-hk-\(UUID().uuidString.prefix(8)).sock"
        let server = ControlServer(
            socketPath: socket, logger: SilentLogger(),
            stream: { request, write in await world.service.stream(request, write: write) },
            handle: { request in await world.service.handle(request) }
        )
        XCTAssertEqual(server.start(), .listening)
        world.startTelemetry()
        return HookServe(
            world: world, server: server, harness: CLIBinaryHarness(binary: binary, socketPath: socket), socket: socket
        )
    }

    func seedJobs(_ rig: SlotRig, _ harness: CLIBinaryHarness) async throws {
        rig.world.historyClient.tokenError = nil
        rig.world.historyClient.repositories = ["example-org/app", "example-org/other"]
        let now = Date()
        rig.world.historyClient.jobs = [
            job(id: 81, name: "unit", repositoryHint: now, setup: 20, runner: "mac-template-1"),
            job(id: 82, name: "slow-setup", repositoryHint: now, setup: 90, runner: "mac-template-1"),
            job(id: 83, name: "skip-me", repositoryHint: now, setup: 5, runner: "mac-template-1"),
            GitHubWorkflowJob(
                id: 84, runID: 84, runAttempt: 1, workflowName: "CI", status: "completed", conclusion: "success",
                createdAt: now.addingTimeInterval(-80), startedAt: now.addingTimeInterval(-70),
                completedAt: now.addingTimeInterval(-40),
                labels: ["tartelet"], runnerName: "mac-template-1", name: "other",
                steps: [
                    GitHubWorkflowStep(
                        name: "Lint", number: 1, status: "completed", conclusion: "success",
                        startedAt: now.addingTimeInterval(-70), completedAt: now.addingTimeInterval(-40)
                    )
                ]
            )
        ]
        let imported = try await run(harness, ["history", "import"])
        XCTAssertEqual(imported.exit, 0, imported.stdoutText)
        await rig.world.history.load()
    }

    func job(id: Int, name: String, repositoryHint now: Date, setup: TimeInterval, runner: String) -> GitHubWorkflowJob {
        let start = now.addingTimeInterval(-120)
        return GitHubWorkflowJob(
            id: id, runID: id, runAttempt: 1, workflowName: "CI", status: "completed", conclusion: "success",
            createdAt: now.addingTimeInterval(-180), startedAt: start, completedAt: now.addingTimeInterval(-20),
            labels: ["tartelet"], runnerName: runner, name: name,
            steps: [
                GitHubWorkflowStep(
                    name: "Checkout", number: 1, status: "completed", conclusion: "success",
                    startedAt: start, completedAt: start.addingTimeInterval(5)
                ),
                GitHubWorkflowStep(
                    name: "Restore cache", number: 2, status: "completed", conclusion: "success",
                    startedAt: start.addingTimeInterval(5), completedAt: start.addingTimeInterval(5 + setup)
                )
            ]
        )
    }

    func cacheReport(
        jobID: Int, result: String, restore: Double = 1, save: Double = 1, size: Int = 100,
        persistent: Bool = false, template: String? = nil
    ) -> Data {
        var object: [String: Any] = [
            "kind": "cache",
            "repository": "example-org/app",
            "jobID": jobID,
            "step": 2,
            "stepName": "Restore cache",
            "key": "npm-\(jobID)",
            "result": result,
            "sizeBytes": size,
            "restoreSeconds": restore,
            "saveSeconds": save,
            "persistent": persistent
        ]
        if let template {
            object["template"] = template
        }
        return (try? JSONSerialization.data(withJSONObject: object)) ?? Data()
    }

    func selectiveSkipped(jobID: Int, saved: Double) -> Data {
        (try? JSONSerialization.data(withJSONObject: [
            "kind": "selective",
            "repository": "example-org/app",
            "jobID": jobID,
            "outcome": "skipped",
            "estimatedSavedSeconds": saved
        ])) ?? Data()
    }

    func selectiveReduced(jobID: Int, run: Int, skipped: Int, saved: Double) -> Data {
        (try? JSONSerialization.data(withJSONObject: [
            "kind": "selective",
            "repository": "example-org/app",
            "jobID": jobID,
            "outcome": "reduced",
            "testsRun": run,
            "testsSkipped": skipped,
            "estimatedSavedSeconds": saved
        ])) ?? Data()
    }
}

func storedJSON(_ folder: URL, named: String, contains jobID: Int) -> Bool {
    let url = folder.appending(path: named)
    guard let data = try? Data(contentsOf: url),
          let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let cache = object["cache"] as? [[String: Any]] else {
        return false
    }
    return cache.contains { $0["jobID"] as? Int == jobID }
}

func waitUntil(timeout: TimeInterval = 5, _ condition: @escaping () -> Bool) async throws {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if condition() {
            return
        }
        try await Task.sleep(nanoseconds: 50_000_000)
    }
    XCTFail("timed out waiting for hook reports to land on disk")
}

@MainActor
struct HookServe {
    var world: World
    var server: ControlServer
    var harness: CLIBinaryHarness
    var socket: String

    func stop() {
        world.stopTelemetry()
        server.stop()
        unlink(socket)
    }

    /// Stops the server and waits until nothing is left to write to the store.
    func finish() async {
        server.stop()
        unlink(socket)
        await world.stopTelemetryAndFlush()
    }
}

func fileIdentity(_ url: URL) throws -> (fileNumber: Int, contents: Data) {
    let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
    return (try XCTUnwrap(attributes[.systemFileNumber] as? Int), try Data(contentsOf: url))
}
