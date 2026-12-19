import ControlData
import ControlProtocol
import Foundation
import GitHubDomain
import HistoryDomain
import VirtualMachineDomain
import XCTest

/// Step timings, JUnit analytics and wait decomposition through the shipped `tartelet` binary.
@MainActor
final class CLIBinaryHarnessStepAnalyticsTests: XCTestCase {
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

    func testHistoryImportStoresStepsAndJUnitThenAnalyticsStepsAndTestsReply() async throws {
        let (rig, harness) = try await started()
        let secret = "planted-secret-analytics-never-store"
        try await seed(rig, secret: secret)

        let first = try await run(harness, ["history", "import"])
        XCTAssertEqual(first.exit, 0, first.stdoutText)
        XCTAssertEqual(first.result["added"] as? Int, 2)
        let second = try await run(harness, ["history", "import"])
        XCTAssertEqual(second.exit, 0, second.stdoutText)
        XCTAssertEqual(second.result["added"] as? Int, 0)
        XCTAssertEqual(second.result["jobs"] as? Int, first.result["jobs"] as? Int)

        await rig.world.history.load()
        let stored = rig.world.history.recordedJobs
        XCTAssertEqual(stored.count, 2)
        XCTAssertEqual(Set(stored.compactMap(\.name)), ["unit", "lint"])
        let unit = try XCTUnwrap(stored.first { $0.name == "unit" })
        XCTAssertEqual(unit.steps.map(\.name), ["Checkout", "Test"])
        XCTAssertEqual(unit.steps[1].durationSeconds, 80)
        XCTAssertEqual(unit.tests?.failing, ["AppTests.testFail"])
        XCTAssertNil(stored.first { $0.name == "lint" }?.tests)
        let encoded = try JSONEncoder().encode(rig.world.history.historyLedger)
        XCTAssertFalse(String(bytes: encoded, encoding: .utf8)?.contains(secret) ?? true)

        let steps = try await run(harness, ["analytics", "steps", "--job-name", "unit"])
        XCTAssertEqual(steps.exit, 0, steps.stdoutText)
        XCTAssertEqual(steps.result["jobs"] as? Int, 1)
        let stepRows = try XCTUnwrap(steps.result["steps"] as? [[String: Any]])
        XCTAssertEqual(stepRows.map { $0["name"] as? String }, ["Checkout", "Test"])
        let testStep = try XCTUnwrap(stepRows.first { $0["name"] as? String == "Test" })
        XCTAssertEqual(((testStep["duration"] as? [String: Any])?["p50"] as? NSNumber)?.doubleValue, 80)
        XCTAssertEqual(testStep["slowest"] as? Bool, true)
        let waits = try XCTUnwrap(steps.result["waits"] as? [String: Any])
        XCTAssertNotNil(waits["macOS"])
        XCTAssertNotNil(waits["linux"])
        let macOS = try XCTUnwrap(waits["macOS"] as? [String: Any])
        XCTAssertEqual(macOS["jobs"] as? Int, 1)
        XCTAssertNotNil((macOS["queue"] as? [String: Any])?["p50"])
        XCTAssertNotNil((macOS["provisioning"] as? [String: Any])?["totalSeconds"])
        XCTAssertEqual((waits["linux"] as? [String: Any])?["jobs"] as? Int, 0)

        let tests = try await run(harness, ["analytics", "tests", "--repo", "example-org/app", "--workflow", "CI"])
        XCTAssertEqual(tests.exit, 0, tests.stdoutText)
        XCTAssertEqual(tests.result["jobs"] as? Int, 2)
        XCTAssertEqual(tests.result["jobsWithTestData"] as? Int, 1)
        XCTAssertEqual(tests.result["jobsWithoutTestData"] as? Int, 1)
        XCTAssertEqual(tests.result["failed"] as? Int, 1)
        let failures = try XCTUnwrap(tests.result["failures"] as? [[String: Any]])
        XCTAssertEqual(failures.first?["name"] as? String, "AppTests.testFail")
        let slowest = try XCTUnwrap(tests.result["slowest"] as? [[String: Any]])
        XCTAssertEqual(slowest.first?["name"] as? String, "AppTests.testSlow")
        XCTAssertNotNil(tests.result["waits"])
        XCTAssertFalse(tests.stdoutText.contains(secret))
        XCTAssertFalse(steps.stdoutText.contains(secret))
    }

    func testAnalyticsStepsAndTestsRejectABadSinceAndStayReadOnly() async throws {
        let (rig, harness) = try await started()
        try await seed(rig, secret: "unused")
        _ = try await run(harness, ["history", "import"])
        let calls = rig.world.historyClient.calls

        let bad = try await run(harness, ["analytics", "steps", "--since", "nope"])
        XCTAssertEqual(bad.exit, 2, bad.stdoutText)
        XCTAssertEqual(bad.code, "invalidSince")
        let badTests = try await run(harness, ["analytics", "tests", "--since", "soon"])
        XCTAssertEqual(badTests.exit, 2, badTests.stdoutText)
        XCTAssertEqual(badTests.code, "invalidSince")

        let filtered = try await run(harness, ["analytics", "steps", "--repo", "example-org/other"])
        XCTAssertEqual(filtered.exit, 0, filtered.stdoutText)
        XCTAssertEqual(filtered.result["jobs"] as? Int, 0)

        XCTAssertEqual(rig.world.historyClient.calls, calls, "analytics steps and tests never call GitHub")
        XCTAssertFalse(rig.world.pools.isAnyStarted)
    }

    func testAnalyticsStepsAndTestsExit69WhenTheAppIsClosedAndSchemaDescribesThem() async throws {
        let binary = try CLIBinaryHarness.requireBinary()
        let missing = CLIBinaryHarness(binary: binary, socketPath: "/tmp/tt-st-missing-\(UUID().uuidString.prefix(8)).sock")
        for arguments in [["analytics", "steps"], ["analytics", "tests"]] {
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
        for name in ["analytics steps", "analytics tests"] {
            let command = try XCTUnwrap(byName[name])
            XCTAssertEqual(command["writes"] as? Bool, false)
            let flags = Set((command["flags"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String })
            XCTAssertTrue(flags.isSuperset(of: ["--repo", "--workflow", "--job-name", "--since"]))
        }
        let imported = try XCTUnwrap(byName["history import"])
        XCTAssertTrue((imported["details"] as? String ?? "").contains("step"))
        XCTAssertTrue((imported["details"] as? String ?? "").contains("JUnit"))

        let (rig, harness) = try await started()
        try await seed(rig, secret: "unused")
        _ = try await run(harness, ["history", "import"])
        for (arguments, name) in [
            (["analytics", "steps"], "analytics steps"),
            (["analytics", "tests"], "analytics tests"),
            (["analytics", "steps", "--since", "nope"], "analytics steps"),
            (["analytics", "tests", "--since", "nope"], "analytics tests")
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

    private func seed(_ rig: SlotRig, secret: String) async throws {
        rig.world.historyClient.tokenError = nil
        let now = Date()
        rig.world.historyClient.jobs = [unitJob(now: now), lintJob(now: now)]
        let zip = try zipArtifact(junitXML(secret: secret))
        rig.world.historyClient.artifacts[70] = [
            GitHubRunArtifact(id: 501, name: "unit-junit", sizeInBytes: zip.count, expired: false, createdAt: now.addingTimeInterval(-15))
        ]
        rig.world.historyClient.artifactZips[501] = zip
        await rig.world.history.load()
        for kind in [VirtualMachineLifecycleEvent.Kind.fleetStarted, .admitted, .started, .runnerLaunched] {
            let slot = kind == .fleetStarted ? nil : "mac-template-1"
            rig.world.history.record(VirtualMachineLifecycleEvent(kind: kind, slot: slot, template: "mac-template"), pool: .macOS)
        }
    }

    private func unitJob(now: Date) -> GitHubWorkflowJob {
        let start = now.addingTimeInterval(-120)
        return GitHubWorkflowJob(
            id: 77, runID: 70, runAttempt: 1, workflowName: "CI", status: "completed", conclusion: "failure",
            createdAt: now.addingTimeInterval(-180), startedAt: start, completedAt: now.addingTimeInterval(-20),
            labels: ["tartelet"], runnerName: "mac-template-1", name: "unit",
            steps: [
                GitHubWorkflowStep(
                    name: "Checkout", number: 1, status: "completed", conclusion: "success",
                    startedAt: start, completedAt: start.addingTimeInterval(20)
                ),
                GitHubWorkflowStep(
                    name: "Test", number: 2, status: "completed", conclusion: "failure",
                    startedAt: start.addingTimeInterval(20), completedAt: start.addingTimeInterval(100)
                )
            ]
        )
    }

    private func lintJob(now: Date) -> GitHubWorkflowJob {
        GitHubWorkflowJob(
            id: 78, runID: 71, runAttempt: 1, workflowName: "CI", status: "completed", conclusion: "success",
            createdAt: now.addingTimeInterval(-90), startedAt: now.addingTimeInterval(-80),
            completedAt: now.addingTimeInterval(-40),
            labels: ["tartelet"], runnerName: "mac-template-1", name: "lint",
            steps: [
                GitHubWorkflowStep(
                    name: "Lint", number: 1, status: "completed", conclusion: "success",
                    startedAt: now.addingTimeInterval(-80), completedAt: now.addingTimeInterval(-40)
                )
            ]
        )
    }

    private func junitXML(secret: String) -> String {
        """
        <?xml version="1.0"?>
        <testsuite name="AppTests" tests="2" failures="1">
          <testcase classname="AppTests" name="testSlow" time="3.25"/>
          <testcase classname="AppTests" name="testFail" time="0.40">
            <failure message="\(secret)">\(secret)</failure>
          </testcase>
        </testsuite>
        """
    }
}

private func zipArtifact(_ xml: String) throws -> Data {
    let folder = FileManager.default.temporaryDirectory.appending(path: "cli-junit-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = folder.appending(path: "junit.xml")
    try xml.write(to: file, atomically: true, encoding: .utf8)
    let archive = folder.appending(path: "artifact.zip")
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
    process.arguments = ["-q", "-j", archive.path, file.path]
    try process.run()
    process.waitUntilExit()
    XCTAssertEqual(process.terminationStatus, 0)
    return try Data(contentsOf: archive)
}
