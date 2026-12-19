@testable import HistoryDomain
import VirtualMachineDomain
import XCTest

final class JobWaitAnalyticsTests: XCTestCase {
    func testWaitSplitsUpstreamQueueAndProvisioningFromLifecycleEvents() {
        var ledger = JobHistoryLedger(host: "test-host", recordingSince: date("2031-05-06T09:00:00Z"))
        ledger.upsert([
            JobRecord(
                repository: "example-org/app", jobID: 1, runID: 9, runAttempt: 1, workflow: "CI", pool: .linux,
                ranHere: true, status: .completed, conclusion: "success",
                createdAt: date("2031-05-06T10:00:00Z"), startedAt: date("2031-05-06T10:10:00Z"),
                completedAt: date("2031-05-06T10:20:00Z"), runnerName: "linux-template-1", name: "build"
            ),
            JobRecord(
                repository: "example-org/app", jobID: 2, runID: 9, runAttempt: 1, workflow: "CI", pool: .linux,
                ranHere: true, status: .completed, conclusion: "success",
                createdAt: date("2031-05-06T10:20:00Z"), startedAt: date("2031-05-06T10:25:00Z"),
                completedAt: date("2031-05-06T10:30:00Z"), runnerName: "linux-template-1", name: "test"
            )
        ])
        for record in [
            lifecycle(.fleetStarted, .linux, "2031-05-06T09:50:00Z"),
            lifecycle(.admitted, .linux, "2031-05-06T10:00:00Z", slot: "linux-template-1"),
            lifecycle(.started, .linux, "2031-05-06T10:01:00Z", slot: "linux-template-1"),
            lifecycle(.runnerLaunched, .linux, "2031-05-06T10:03:00Z", slot: "linux-template-1"),
            lifecycle(.exited, .linux, "2031-05-06T10:20:00Z", slot: "linux-template-1"),
            lifecycle(.deleted, .linux, "2031-05-06T10:20:20Z", slot: "linux-template-1"),
            lifecycle(.admitted, .linux, "2031-05-06T10:20:20Z", slot: "linux-template-1"),
            lifecycle(.started, .linux, "2031-05-06T10:21:20Z", slot: "linux-template-1"),
            lifecycle(.runnerLaunched, .linux, "2031-05-06T10:23:20Z", slot: "linux-template-1")
        ] {
            ledger.record(record)
        }

        let first = JobWaitDecomposition.wait(
            for: ledger.jobs[0], siblings: ledger.jobs, lifecycle: ledger.lifecycle, recordingSince: ledger.recordingSince
        )
        XCTAssertEqual(first.delaySeconds, 600)
        XCTAssertEqual(first.upstream.seconds, 0)
        XCTAssertEqual(first.provisioning.seconds, 180, "clone, boot and readiness from admit 10:00 to launch 10:03")
        XCTAssertEqual(first.queue.seconds, 420, "the rest of the 10-minute delay is queue wait")

        let second = JobWaitDecomposition.wait(
            for: ledger.jobs[1], siblings: ledger.jobs, lifecycle: ledger.lifecycle, recordingSince: ledger.recordingSince
        )
        XCTAssertEqual(second.upstream.seconds, 1_200, "the later job was created 20 minutes after the run's first job")
        XCTAssertEqual(second.delaySeconds, 300)
        XCTAssertEqual(second.provisioning.seconds, 180, "admit 10:20:20 to launch 10:23:20, clipped to the job's queued window")
        XCTAssertEqual(second.queue.seconds, 120)
    }

    func testUnknownWaitPartsCarryAReason() {
        let recording = date("2031-05-06T11:00:00Z")
        let elsewhere = JobRecord(
            repository: "example-org/app", jobID: 3, runID: 1, runAttempt: 1, workflow: "CI", pool: .linux,
            ranHere: false, status: .completed, conclusion: "success",
            createdAt: date("2031-05-06T10:00:00Z"), startedAt: date("2031-05-06T10:01:00Z"),
            completedAt: date("2031-05-06T10:02:00Z"), runnerName: "other-1", name: "build"
        )
        let wait = JobWaitDecomposition.wait(for: elsewhere, siblings: [elsewhere], lifecycle: [], recordingSince: recording)
        XCTAssertEqual(wait.queue.unknownReason, JobWaitDecomposition.notHere)
        XCTAssertEqual(wait.provisioning.unknownReason, JobWaitDecomposition.notHere)
        XCTAssertNil(wait.queue.seconds)

        let queued = JobRecord(
            repository: "example-org/app", jobID: 4, runID: 1, runAttempt: 1, workflow: "CI", pool: .linux,
            ranHere: false, status: .queued, conclusion: nil,
            createdAt: date("2031-05-06T10:00:00Z"), startedAt: nil, completedAt: nil, runnerName: nil, name: "build"
        )
        let unstarted = JobWaitDecomposition.wait(for: queued, siblings: [queued], lifecycle: [], recordingSince: recording)
        XCTAssertEqual(unstarted.upstream.unknownReason, JobWaitDecomposition.notStarted)
    }

    func testStepAndTestAnalyticsReportPercentilesSharesFailuresAndWaits() throws {
        let ledger = analyticsLedger()
        let steps = JobHistoryAnalytics.steps(in: ledger, filter: AnalyticsFilter(jobName: "unit"))
        XCTAssertEqual(steps.jobs, 2)
        let checkout = try XCTUnwrap(steps.steps.first { $0.name == "Checkout" })
        XCTAssertEqual(checkout.duration.p50, 20)
        XCTAssertEqual(checkout.duration.p90, 40)
        XCTAssertEqual(checkout.shareOfJobTime.p50, 0.2)
        let testStep = try XCTUnwrap(steps.steps.first { $0.name == "Test" })
        XCTAssertTrue(testStep.slowest)
        XCTAssertEqual(steps.waits.map(\.pool), ["macOS", "linux"])
        let tests = JobHistoryAnalytics.tests(in: ledger, filter: AnalyticsFilter())
        XCTAssertEqual(tests.jobs, 3)
        XCTAssertEqual(tests.jobsWithTestData, 2)
        XCTAssertEqual(tests.jobsWithoutTestData, 1)
        XCTAssertEqual(tests.failed, 2)
        XCTAssertEqual(tests.repeatedlyFailing.map(\.name), ["AppTests.testFail"])
        XCTAssertEqual(tests.repeatedlyFailing.first?.failures, 2)
        XCTAssertEqual(tests.slowest.first?.name, "AppTests.testSlow")
        XCTAssertEqual(tests.slowest.first?.duration.p50, 4.5)
        XCTAssertEqual(tests.slowest.first?.duration.p90, 5.5)
        XCTAssertEqual(tests.waits.first { $0.pool == "linux" }?.jobs, 3)
    }

    private func analyticsLedger() -> JobHistoryLedger {
        var ledger = JobHistoryLedger(host: "test-host", recordingSince: date("2031-05-06T09:00:00Z"))
        ledger.upsert([
            failedUnit(
                id: 1, slow: 4.5,
                times: StepTimes(
                    created: "2031-05-06T10:00:00Z", started: "2031-05-06T10:00:10Z", completed: "2031-05-06T10:01:50Z",
                    checkout: 20, test: 80
                )
            ),
            failedUnit(
                id: 2, slow: 5.5,
                times: StepTimes(
                    created: "2031-05-06T11:00:00Z", started: "2031-05-06T11:00:10Z", completed: "2031-05-06T11:02:10Z",
                    checkout: 40, test: 80
                )
            ),
            jobWithSteps(
                id: 3, name: "lint",
                times: StepTimes(
                    created: "2031-05-06T12:00:00Z", started: "2031-05-06T12:00:05Z", completed: "2031-05-06T12:00:25Z",
                    checkout: 10, test: 10
                )
            )
        ])
        return ledger
    }

    private func failedUnit(id: Int, slow: Double, times: StepTimes) -> JobRecord {
        jobWithSteps(
            id: id, name: "unit", times: times,
            tests: JobTestRecord(
                total: 3, passed: 2, failed: 1, skipped: 0, failing: ["AppTests.testFail"],
                slowest: [JobSlowTest(name: "AppTests.testSlow", durationSeconds: slow)]
            )
        )
    }

    private struct StepTimes {
        var created: String
        var started: String
        var completed: String
        var checkout: TimeInterval
        var test: TimeInterval
    }

    private func jobWithSteps(id: Int, name: String, times: StepTimes, tests: JobTestRecord? = nil) -> JobRecord {
        let start = date(times.started)
        return JobRecord(
            repository: "example-org/app", jobID: id, runID: id, runAttempt: 1, workflow: "CI", pool: .linux,
            ranHere: false, status: .completed, conclusion: "success",
            createdAt: date(times.created), startedAt: start, completedAt: date(times.completed),
            runnerName: "linux-template-1", name: name,
            steps: [
                JobStepRecord(
                    name: "Checkout", number: 1, status: "completed", conclusion: "success",
                    startedAt: start, completedAt: start.addingTimeInterval(times.checkout)
                ),
                JobStepRecord(
                    name: "Test", number: 2, status: "completed", conclusion: "success",
                    startedAt: start.addingTimeInterval(times.checkout),
                    completedAt: start.addingTimeInterval(times.checkout + times.test)
                )
            ],
            tests: tests
        )
    }
}
