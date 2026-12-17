import Foundation
import HistoryData
import HistoryDomain
import VirtualMachineDomain
import XCTest

final class FileJobHistoryStoreTests: XCTestCase {
    func testLedgerSurvivesARestartAndStoresOnlyTimingAndRoutingFields() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(component: UUID().uuidString)
        defer {
            try? FileManager.default.removeItem(at: directory)
        }
        let fileURL = directory.appending(component: "History/job-history.json")
        let now = Date(timeIntervalSince1970: 1_950_000_000)
        var ledger = JobHistoryLedger(host: "test-host", recordingSince: now)
        ledger.upsert([JobRecord(
            repository: "example-org/app",
            jobID: 1,
            runID: 2,
            runAttempt: 1,
            workflow: "CI",
            pool: .linux,
            ranHere: true,
            status: .completed,
            conclusion: "success",
            createdAt: now,
            startedAt: now.addingTimeInterval(60),
            completedAt: now.addingTimeInterval(600),
            runnerName: "linux 1"
        )])
        ledger.record(LifecycleRecord(
            date: now,
            pool: .linux,
            event: VirtualMachineLifecycleEvent(kind: .held, slot: "linux-1", template: "ubuntu", detail: "Memory pressure is warning")
        ))

        try await FileJobHistoryStore(fileURL: fileURL).save(ledger)
        let reloaded = try await FileJobHistoryStore(fileURL: fileURL).load()

        XCTAssertEqual(reloaded, ledger)
        let attributes = try FileManager.default.attributesOfItem(atPath: fileURL.path(percentEncoded: false))
        XCTAssertEqual(attributes[.posixPermissions] as? Int, 0o600)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: fileURL)) as? [String: Any])
        let job = try XCTUnwrap((json["jobs"] as? [[String: Any]])?.first)
        XCTAssertEqual(Set(job.keys), [
            "repository", "jobID", "runID", "runAttempt", "workflow", "pool", "ranHere",
            "status", "conclusion", "createdAt", "startedAt", "completedAt", "runnerName"
        ])
    }

    func testMissingFileMeansANewInstallation() async throws {
        let fileURL = FileManager.default.temporaryDirectory.appending(component: "\(UUID().uuidString).json")
        let loaded = try await FileJobHistoryStore(fileURL: fileURL).load()
        XCTAssertNil(loaded)
    }
}
