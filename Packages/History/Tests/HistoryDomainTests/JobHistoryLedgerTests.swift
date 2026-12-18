@testable import HistoryDomain
import VirtualMachineDomain
import XCTest

final class JobHistoryLedgerTests: XCTestCase {
    func testNewInstallationShowsNothingObservedYet() {
        let now = date("2031-05-06T12:00:00Z")
        let report = JobHistoryReport(ledger: JobHistoryLedger(host: "test-host", recordingSince: now), now: now)

        XCTAssertEqual(report.state, .notImported)
        XCTAssertNil(report.coverage)
        XCTAssertEqual(report.repositories, [])
        XCTAssertEqual(report[.macOS].jobs, 0)
        XCTAssertNil(report[.macOS].medianDelay)
        XCTAssertNil(report[.linux].availability)
        XCTAssertEqual(report.gaps, [.notImported, .availabilityNotRecorded])
    }

    func testAvailabilityProvisioningHeldTimeAndCleanupComeFromLifecycleEvents() {
        let now = date("2031-05-06T13:00:00Z")
        var ledger = JobHistoryLedger(host: "test-host", recordingSince: date("2031-05-06T09:00:00Z"))
        ledger.coverage["example-org/app"] = DateInterval(start: date("2031-05-06T08:00:00Z"), end: now)
        ledger.lastImport = ImportSummary(date: now, outcome: .complete)
        for record in [
            lifecycle(.fleetStarted, .linux, "2031-05-06T10:00:00Z"),
            lifecycle(.admitted, .linux, "2031-05-06T10:00:00Z", slot: "linux-1"),
            lifecycle(.started, .linux, "2031-05-06T10:02:00Z", slot: "linux-1"),
            lifecycle(.exited, .linux, "2031-05-06T11:00:00Z", slot: "linux-1"),
            lifecycle(.deleted, .linux, "2031-05-06T11:01:00Z", slot: "linux-1"),
            lifecycle(.held, .linux, "2031-05-06T11:01:00Z", slot: "linux-1"),
            lifecycle(.admitted, .linux, "2031-05-06T11:31:00Z", slot: "linux-1"),
            lifecycle(.started, .linux, "2031-05-06T11:33:00Z", slot: "linux-1"),
            lifecycle(.fleetStopped, .linux, "2031-05-06T12:00:00Z"),
            lifecycle(.fleetStarted, .macOS, "2031-05-06T09:30:00Z"),
            // The app went away without stopping the pool, so the next start is a discontinuity.
            lifecycle(.fleetStarted, .macOS, "2031-05-06T12:30:00Z")
        ] {
            ledger.record(record)
        }

        let report = JobHistoryReport(ledger: ledger, now: now)
        let linux = try? XCTUnwrap(report[.linux].availability)
        XCTAssertEqual(linux?.onlineSeconds, 7_200)
        XCTAssertEqual(linux?.guestSeconds, 3_480 + 1_620)
        XCTAssertEqual(linux?.provisioningSeconds, 240)
        XCTAssertEqual(linux?.cleanupSeconds, 60)
        XCTAssertEqual(linux?.heldSeconds, 1_800)
        XCTAssertEqual(linux?.offlineSeconds, 7_200)
        XCTAssertEqual(linux?.discontinuities, 0)
        let mac = try? XCTUnwrap(report[.macOS].availability)
        XCTAssertEqual(mac?.discontinuities, 1)
        XCTAssertEqual(mac?.onlineSeconds, 1_800)
        XCTAssertTrue(report.gaps.contains(.availabilityRecordedSince(date("2031-05-06T09:00:00Z"))))
        XCTAssertTrue(report.gaps.contains(.discontinuity(.macOS, 1)))
        XCTAssertTrue(report.gaps.contains(.offline(.linux, 7_200)))
    }

    func testExpiryKeepsTwentyEightDaysAndTheStateActiveAtTheBoundary() {
        let now = date("2031-06-30T00:00:00Z")
        var ledger = JobHistoryLedger(host: "test-host", recordingSince: date("2031-04-01T00:00:00Z"))
        ledger.upsert([
            jobRecord(1, created: "2031-05-20T10:00:00Z", completed: "2031-05-20T10:30:00Z"),
            jobRecord(2, created: "2031-06-01T23:00:00Z", completed: "2031-06-02T01:00:00Z"),
            jobRecord(3, created: "2031-05-01T10:00:00Z", completed: nil),
            jobRecord(4, created: "2031-06-10T10:00:00Z", completed: "2031-06-10T10:20:00Z")
        ])
        for record in [
            lifecycle(.fleetStarted, .linux, "2031-05-01T00:00:00Z"),
            lifecycle(.started, .linux, "2031-05-25T00:00:00Z", slot: "linux-1"),
            lifecycle(.exited, .linux, "2031-05-26T00:00:00Z", slot: "linux-1"),
            lifecycle(.started, .linux, "2031-06-05T00:00:00Z", slot: "linux-1")
        ] {
            ledger.record(record)
        }
        ledger.coverage["example-org/app"] = DateInterval(start: date("2031-05-01T00:00:00Z"), end: date("2031-06-29T00:00:00Z"))
        ledger.coverage["example-org/old"] = DateInterval(start: date("2031-05-01T00:00:00Z"), end: date("2031-05-20T00:00:00Z"))

        ledger.expire(now: now)

        let cutoff = date("2031-06-02T00:00:00Z")
        XCTAssertEqual(ledger.jobs.map(\.jobID).sorted(), [2, 4])
        XCTAssertEqual(ledger.lifecycle.map(\.event.kind), [.fleetStarted, .exited, .started])
        XCTAssertEqual(ledger.coverage, ["example-org/app": DateInterval(start: cutoff, end: date("2031-06-29T00:00:00Z"))])
        XCTAssertEqual(ledger.recordingSince, cutoff)
        // The pool started before the window and never stopped, so it was online for the whole window.
        let availability = JobHistoryReport(ledger: ledger, now: now)[.linux].availability
        XCTAssertEqual(availability?.onlineSeconds, date("2031-06-29T00:00:00Z").timeIntervalSince(cutoff))
    }

    func testLifecycleRetentionIsBoundedEvenWithinTheWindow() {
        let now = date("2031-05-06T12:00:00Z")
        var ledger = JobHistoryLedger(host: "test-host", recordingSince: now)
        for index in 0 ..< JobHistoryLedger.maximumLifecycleRecords + 10 {
            ledger.record(LifecycleRecord(
                date: now.addingTimeInterval(Double(index)),
                pool: .linux,
                event: VirtualMachineLifecycleEvent(kind: .held, slot: "linux-1", template: "linux-template")
            ))
        }
        XCTAssertEqual(ledger.lifecycle.count, JobHistoryLedger.maximumLifecycleRecords)
        XCTAssertEqual(ledger.lifecycle.first?.date, now.addingTimeInterval(10))
    }

    func testARepositoryNoLongerListedStopsLimitingTheCommonCoverage() {
        let first = date("2031-05-06T12:00:00Z")
        let later = date("2031-05-07T12:00:00Z")
        let since = date("2031-05-01T00:00:00Z")
        var ledger = JobHistoryLedger(host: "test-host", recordingSince: since)
        ledger.apply(JobImport(
            date: first,
            jobs: [],
            covered: ["example-org/app": DateInterval(start: since, end: first), "example-org/old": DateInterval(start: since, end: first)],
            outcome: .complete
        ))

        var failed = ledger
        failed.apply(JobImport(date: later, jobs: [], covered: [:], outcome: .failed("offline")))
        XCTAssertEqual(failed.coverage.keys.sorted(), ["example-org/app", "example-org/old"], "a failed listing says nothing about which repositories exist")

        var partial = ledger
        partial.apply(JobImport(
            date: later,
            jobs: [],
            covered: ["example-org/app": DateInterval(start: first, end: later)],
            outcome: .partial([RepositoryProblem(repository: "example-org/old", kind: .incomplete)])
        ))
        XCTAssertEqual(partial.coverage.keys.sorted(), ["example-org/app", "example-org/old"], "a repository listed but not read keeps its coverage")

        ledger.apply(JobImport(date: later, jobs: [], covered: ["example-org/app": DateInterval(start: first, end: later)], outcome: .complete))
        let report = JobHistoryReport(ledger: ledger, now: later)
        XCTAssertEqual(report.repositories, ["example-org/app"])
        XCTAssertEqual(report.coverage, DateInterval(start: since, end: later))
    }

    private func jobRecord(_ id: Int, created: String, completed: String?) -> JobRecord {
        JobRecord(
            repository: "example-org/app",
            jobID: id,
            runID: 1,
            runAttempt: 1,
            workflow: "CI",
            pool: .linux,
            ranHere: false,
            status: completed == nil ? .queued : .completed,
            conclusion: completed == nil ? nil : "success",
            createdAt: date(created),
            startedAt: completed == nil ? nil : date(created),
            completedAt: completed.map(date),
            runnerName: "worker 1"
        )
    }
}
