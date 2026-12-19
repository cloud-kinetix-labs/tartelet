import GitHubDomain
@testable import HistoryDomain
import XCTest

final class JobHistoryStepImportTests: XCTestCase {
    func testImportRecordsJobNameAndStepTimingsWithoutDuplicatingOnReimport() async throws {
        let client = FakeHistoryClient()
        let now = date("2031-05-06T12:00:00Z")
        client.runs["example-org/app"] = [1: [
            job(
                1, created: "2031-05-06T10:00:00Z", started: "2031-05-06T10:01:00Z", completed: "2031-05-06T10:11:00Z",
                name: "unit",
                steps: [
                    GitHubWorkflowStep(
                        name: "Checkout", number: 1, status: "completed", conclusion: "success",
                        startedAt: date("2031-05-06T10:01:00Z"), completedAt: date("2031-05-06T10:01:20Z")
                    ),
                    GitHubWorkflowStep(
                        name: "Test", number: 2, status: "completed", conclusion: "failure",
                        startedAt: date("2031-05-06T10:01:20Z"), completedAt: date("2031-05-06T10:10:20Z")
                    )
                ]
            )
        ]]
        var ledger = JobHistoryLedger(host: "test-host", recordingSince: now)
        let importer = JobHistoryImporter(client: client)
        await importer.importJobs(into: &ledger, runnerScope: .organization, routing: routing, now: now)
        await importer.importJobs(into: &ledger, runnerScope: .organization, routing: routing, now: now)

        XCTAssertEqual(ledger.jobs.count, 1)
        let stored = try XCTUnwrap(ledger.jobs.first)
        XCTAssertEqual(stored.name, "unit")
        XCTAssertEqual(stored.steps.map(\.name), ["Checkout", "Test"])
        XCTAssertEqual(stored.steps.map(\.number), [1, 2])
        XCTAssertEqual(stored.steps.map(\.status), ["completed", "completed"])
        XCTAssertEqual(stored.steps.map(\.conclusion), ["success", "failure"])
        XCTAssertEqual(stored.steps[0].startedAt, date("2031-05-06T10:01:00Z"))
        XCTAssertEqual(stored.steps[0].completedAt, date("2031-05-06T10:01:20Z"))
        XCTAssertEqual(stored.steps[0].durationSeconds, 20)
        XCTAssertEqual(stored.steps[1].durationSeconds, 540)
        XCTAssertNil(stored.tests, "a job without a JUnit artifact is marked as having no test data")
    }

    func testImportReadsJUnitArtifactCountsFailuresAndSlowestTestsWithoutStoringMessages() async throws {
        let secret = "planted-secret-junit-never-store"
        let zip = try zipFile(named: "junit.xml", contents: junitXML(secret: secret))
        let client = FakeHistoryClient()
        let now = date("2031-05-06T12:00:00Z")
        client.runs["example-org/app"] = [7: [
            job(
                11, run: 7, created: "2031-05-06T10:00:00Z", started: "2031-05-06T10:01:00Z",
                completed: "2031-05-06T10:11:00Z", name: "unit"
            )
        ]]
        client.artifacts["example-org/app#7"] = [
            GitHubRunArtifact(id: 90, name: "unit-results", sizeInBytes: zip.count, expired: false, createdAt: date("2031-05-06T10:11:10Z"))
        ]
        client.artifactZips[90] = zip
        var ledger = JobHistoryLedger(host: "test-host", recordingSince: now)
        await JobHistoryImporter(client: client).importJobs(into: &ledger, runnerScope: .organization, routing: routing, now: now)

        let tests = try XCTUnwrap(ledger.jobs.first?.tests)
        XCTAssertEqual(tests.total, 4)
        XCTAssertEqual(tests.passed, 2)
        XCTAssertEqual(tests.failed, 1)
        XCTAssertEqual(tests.skipped, 1)
        XCTAssertEqual(tests.failing, ["AppTests.testFail"])
        XCTAssertEqual(tests.slowest.first?.name, "AppTests.testSlow")
        XCTAssertEqual(tests.slowest.first?.durationSeconds, 4.5)
        let encoded = try JSONEncoder().encode(ledger)
        let text = String(bytes: encoded, encoding: .utf8) ?? ""
        XCTAssertFalse(text.contains(secret), "failure messages and secrets stay out of stored history")
        XCTAssertFalse(text.contains("<testcase"), "raw JUnit XML is not stored")
        XCTAssertFalse(text.contains("logs"), "raw log bodies are not stored")
    }

    private func junitXML(secret: String) -> String {
        """
        <?xml version="1.0"?>
        <testsuites>
          <testsuite name="AppTests" tests="4" failures="1" skipped="1">
            <testcase classname="AppTests" name="testFast" time="0.10"/>
            <testcase classname="AppTests" name="testSlow" time="4.50"/>
            <testcase classname="AppTests" name="testSkip" time="0.01"><skipped/></testcase>
            <testcase classname="AppTests" name="testFail" time="1.20">
              <failure message="\(secret)">token=\(secret)</failure>
            </testcase>
          </testsuite>
        </testsuites>
        """
    }

    func testJobsWithoutAMatchingArtifactStayWithoutTestData() async throws {
        let client = FakeHistoryClient()
        let now = date("2031-05-06T12:00:00Z")
        client.runs["example-org/app"] = [3: [
            job(21, run: 3, created: "2031-05-06T10:00:00Z", started: "2031-05-06T10:01:00Z", completed: "2031-05-06T10:02:00Z", name: "lint"),
            job(22, run: 3, created: "2031-05-06T10:00:00Z", started: "2031-05-06T10:02:00Z", completed: "2031-05-06T10:04:00Z", name: "build")
        ]]
        var ledger = JobHistoryLedger(host: "test-host", recordingSince: now)
        await JobHistoryImporter(client: client).importJobs(into: &ledger, runnerScope: .organization, routing: routing, now: now)
        XCTAssertEqual(ledger.jobs.map(\.tests), [nil, nil])
        XCTAssertTrue(client.downloadedArtifacts.isEmpty)
    }
}

func zipFile(named name: String, contents: String) throws -> Data {
    let folder = FileManager.default.temporaryDirectory.appending(path: "junit-zip-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = folder.appending(path: name)
    try contents.write(to: file, atomically: true, encoding: .utf8)
    let archive = folder.appending(path: "artifact.zip")
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
    process.arguments = ["-q", "-j", archive.path, file.path]
    try process.run()
    process.waitUntilExit()
    XCTAssertEqual(process.terminationStatus, 0)
    return try Data(contentsOf: archive)
}
