import GitHubDomain
@testable import HistoryDomain
import VirtualMachineDomain
import XCTest

final class JobHistoryImportTests: XCTestCase {
    func testAnonymizedSampleReproducesObservedTotalsAndShowsItsLimits() async throws {
        let fixture = try SampleFixture.load()
        let client = FakeHistoryClient()
        client.pageSize = 7
        client.runs[fixture.repository] = fixture.jobsByRun
        // The sample was the newest 100 runs; GitHub would have held older ones it did not return.
        client.hiddenRuns[fixture.repository] = 2
        let now = date(fixture.importedAt)
        var ledger = JobHistoryLedger(host: "test-host", recordingSince: now)
        let importer = JobHistoryImporter(client: client)

        await importer.importJobs(into: &ledger, runnerScope: .organization, routing: routing, now: now)
        let first = JobHistoryReport(ledger: ledger, now: now)
        await importer.importJobs(into: &ledger, runnerScope: .organization, routing: routing, now: now)
        let second = JobHistoryReport(ledger: ledger, now: now)

        XCTAssertEqual(first, second)
        XCTAssertEqual(ledger.jobs.count, 129)
        let mac = first[.macOS]
        let linux = first[.linux]
        XCTAssertEqual([mac.jobs, linux.jobs], [31, 43])
        XCTAssertEqual(String(format: "%.2f", mac.runnerSeconds / 3_600), "5.91")
        XCTAssertEqual(String(format: "%.2f", linux.runnerSeconds / 3_600), "3.38")
        XCTAssertEqual([mac.medianDelay, mac.p90Delay], [274, 852])
        XCTAssertEqual([linux.medianDelay, linux.p90Delay], [322, 1_303])
        XCTAssertEqual(mac.outcomes + linux.outcomes, [
            .succeeded: 65, .failed: 9, .cancelled: 48, .queued: 4, .running: 2, .skipped: 1
        ])
        XCTAssertEqual(mac.cancelledAfterAssignment + linux.cancelledAfterAssignment, 13)
        XCTAssertGreaterThan(mac.cancelledSeconds + linux.cancelledSeconds, 0)
        XCTAssertEqual(mac.ranHere + linux.ranHere, 0)

        XCTAssertEqual(first.state, .partial)
        XCTAssertEqual(first.repositories, ["example-org/app"])
        XCTAssertEqual(first.coverage, DateInterval(start: date("2031-05-06T08:00:00Z"), end: now))
        XCTAssertLessThan(try XCTUnwrap(first.coverage).duration, 4 * 3_600)
        XCTAssertTrue(first.gaps.contains(.truncated("example-org/app")))
        XCTAssertTrue(first.gaps.contains(.shortCoverage(try XCTUnwrap(first.coverage).duration)))
        XCTAssertTrue(first.gaps.contains(.unfinished(6)))
        XCTAssertTrue(first.gaps.contains(.availabilityNotRecorded))
    }

    func testRepeatedImportsUpdateAttemptsInPlaceAndKeepReruns() async throws {
        let client = FakeHistoryClient()
        let now = date("2031-05-06T12:00:00Z")
        client.runs["example-org/app"] = [1: [
            job(1, status: "completed", conclusion: "failure", created: "2031-05-06T10:00:00Z",
                started: "2031-05-06T10:01:00Z", completed: "2031-05-06T10:11:00Z"),
            job(2, status: "queued", conclusion: nil, created: "2031-05-06T11:55:00Z", started: "2031-05-06T11:55:00Z", runner: nil)
        ]]
        var ledger = JobHistoryLedger(host: "test-host", recordingSince: now)
        let importer = JobHistoryImporter(client: client)
        await importer.importJobs(into: &ledger, runnerScope: .organization, routing: routing, now: now)
        XCTAssertEqual(JobHistoryReport(ledger: ledger, now: now)[.linux].outcomes, [.failed: 1, .queued: 1])

        // The queued job ran, and the failed one was re-run as a second attempt with its own job ID.
        let later = date("2031-05-06T13:00:00Z")
        client.runs["example-org/app"] = [1: [
            job(1, status: "completed", conclusion: "failure", created: "2031-05-06T10:00:00Z",
                started: "2031-05-06T10:01:00Z", completed: "2031-05-06T10:11:00Z"),
            job(2, status: "completed", conclusion: "success", created: "2031-05-06T11:55:00Z",
                started: "2031-05-06T11:58:00Z", completed: "2031-05-06T12:10:00Z"),
            job(3, attempt: 2, status: "completed", conclusion: "success", created: "2031-05-06T12:20:00Z",
                started: "2031-05-06T12:21:00Z", completed: "2031-05-06T12:31:00Z")
        ]]
        await importer.importJobs(into: &ledger, runnerScope: .organization, routing: routing, now: later)
        await importer.importJobs(into: &ledger, runnerScope: .organization, routing: routing, now: later)

        let linux = JobHistoryReport(ledger: ledger, now: later)[.linux]
        XCTAssertEqual(ledger.jobs.count, 3)
        XCTAssertEqual(linux.outcomes, [.failed: 1, .succeeded: 2])
        XCTAssertEqual(linux.jobs, 3)
        XCTAssertEqual(ledger.jobs.map(\.runAttempt).sorted(), [1, 1, 2])
        // The second import re-read the unfinished job's period instead of only what came after the first.
        XCTAssertLessThanOrEqual(try XCTUnwrap(client.runQueries["example-org/app"]), date("2031-05-06T11:55:00Z"))
    }

    func testFailedPageIsRetriedOnceThenLeavesTheRepositoryUncovered() async throws {
        let client = FakeHistoryClient()
        let now = date("2031-05-06T12:00:00Z")
        client.repositories = ["example-org/a", "example-org/b"]
        client.runs["example-org/a"] = [1: (1 ... 3).map { id in
            job(id, created: "2031-05-06T10:00:00Z", started: "2031-05-06T10:01:00Z", completed: "2031-05-06T10:02:00Z")
        }]
        client.runs["example-org/b"] = [5: [
            job(9, run: 5, created: "2031-05-06T10:00:00Z", started: "2031-05-06T10:03:00Z", completed: "2031-05-06T10:04:00Z")
        ]]
        client.jobPageFailures["example-org/a#1#2"] = 2
        var ledger = JobHistoryLedger(host: "test-host", recordingSince: now)
        let importer = JobHistoryImporter(client: client)

        await importer.importJobs(into: &ledger, runnerScope: .organization, routing: routing, now: now)
        let partial = JobHistoryReport(ledger: ledger, now: now)
        XCTAssertEqual(partial.state, .partial)
        XCTAssertEqual(partial.repositories, ["example-org/b"])
        XCTAssertTrue(partial.gaps.contains(.repositoryIncomplete("example-org/a")))
        XCTAssertEqual(partial[.linux].jobs, 1)

        client.jobPageFailures["example-org/a#1#2"] = 1
        await importer.importJobs(into: &ledger, runnerScope: .organization, routing: routing, now: now)
        let complete = JobHistoryReport(ledger: ledger, now: now)
        XCTAssertEqual(complete.state, .complete)
        XCTAssertEqual(complete.repositories, ["example-org/a", "example-org/b"])
        XCTAssertEqual(complete[.linux].jobs, 4)
        XCTAssertEqual(ledger.jobs.count, 4)
    }

    func testMissingPermissionAndMissingRepositoriesHaveTheirOwnStates() async throws {
        let now = date("2031-05-06T12:00:00Z")
        let refused = FakeHistoryClient()
        refused.tokenError = GitHubJobHistoryError.permissionNotGranted
        var ledger = JobHistoryLedger(host: "test-host", recordingSince: now)
        XCTAssertEqual(JobHistoryReport(ledger: ledger, now: now).state, .notImported)

        await JobHistoryImporter(client: refused).importJobs(into: &ledger, runnerScope: .organization, routing: routing, now: now)
        XCTAssertEqual(JobHistoryReport(ledger: ledger, now: now).state, .permissionNotGranted)

        let client = FakeHistoryClient()
        client.repositories = ["example-org/gone", "example-org/hidden", "example-org/app"]
        client.repositoryErrors["example-org/gone"] = GitHubJobHistoryError.repositoryNotFound("example-org/gone")
        client.repositoryErrors["example-org/hidden"] = GitHubJobHistoryError.permissionNotGranted
        await JobHistoryImporter(client: client).importJobs(into: &ledger, runnerScope: .organization, routing: routing, now: now)
        let report = JobHistoryReport(ledger: ledger, now: now)
        XCTAssertEqual(report.state, .partial)
        XCTAssertTrue(report.gaps.contains(.repositoryNotFound("example-org/gone")))
        XCTAssertTrue(report.gaps.contains(.repositoryPermission("example-org/hidden")))
        XCTAssertEqual(report.repositories, ["example-org/app"])
    }

    func testJobsAreAttributedOnceByRunnerThenByLabels() async throws {
        let now = date("2031-05-06T12:00:00Z")
        let client = FakeHistoryClient()
        client.runs["example-org/app"] = [1: [
            job(1, created: "2031-05-06T10:00:00Z", started: "2031-05-06T10:01:00Z", completed: "2031-05-06T10:02:00Z",
                labels: ["mac-label"], runner: "linux-template-2"),
            job(2, created: "2031-05-06T10:00:00Z", started: "2031-05-06T10:01:00Z", completed: "2031-05-06T10:02:00Z", labels: ["Self-Hosted", "Shared"]),
            job(3, created: "2031-05-06T10:00:00Z", started: "2031-05-06T10:01:00Z", completed: "2031-05-06T10:02:00Z", labels: ["ubuntu-latest"])
        ]]
        let sharedRouting = [
            PoolRouting.configured(pool: .macOS, labels: "shared, mac-label", disableDefaultLabels: false, runnerName: "", templateName: "mac-template"),
            PoolRouting.configured(pool: .linux, labels: "shared", disableDefaultLabels: false, runnerName: "", templateName: "linux-template")
        ]
        var ledger = JobHistoryLedger(host: "test-host", recordingSince: now)
        await JobHistoryImporter(client: client).importJobs(into: &ledger, runnerScope: .organization, routing: sharedRouting, now: now)
        let report = JobHistoryReport(ledger: ledger, now: now)

        XCTAssertEqual(ledger.jobs.count, 2)
        XCTAssertEqual(report[.linux].jobs, 1)
        XCTAssertEqual(report[.linux].ranHere, 1)
        XCTAssertEqual(report[.macOS].jobs, 0)
        XCTAssertTrue(report.gaps.contains(.ambiguousEligibility(1)))
    }

    func testConfiguredRoutingAddsGitHubsDefaultLabelsUnlessDisabled() {
        let linux = PoolRouting.configured(pool: .linux, labels: " a ,b,", disableDefaultLabels: false, runnerName: "Linux runner", templateName: "ubuntu")
        XCTAssertEqual(linux.labels, ["a", "b", "self-hosted", "linux", "arm64"])
        XCTAssertTrue(linux.ownsRunner(named: "Linux runner 3"))
        XCTAssertFalse(linux.ownsRunner(named: "ubuntu-3"))
        let mac = PoolRouting.configured(pool: .macOS, labels: "", disableDefaultLabels: true, runnerName: "", templateName: "sonoma")
        XCTAssertEqual(mac.labels, [])
        XCTAssertTrue(mac.ownsRunner(named: "sonoma-1"))
        XCTAssertFalse(mac.ownsRunner(named: "sonoma-x"))
    }
}

private extension Dictionary where Key == AttemptOutcome, Value == Int {
    static func + (lhs: Self, rhs: Self) -> Self {
        lhs.merging(rhs, uniquingKeysWith: +)
    }
}
