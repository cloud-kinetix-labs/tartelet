@testable import HistoryDomain
import VirtualMachineDomain
import XCTest

final class GuestEvidenceTests: XCTestCase {
    func testReadinessProvisioningAndRecycleComeFromEachGuestsOwnEvents() {
        let now = date("2031-05-06T13:00:00Z")
        var ledger = JobHistoryLedger(host: "test-host", recordingSince: date("2031-05-06T09:00:00Z"))
        for record in [
            lifecycle(.fleetStarted, .linux, "2031-05-06T10:00:00Z"),
            lifecycle(.admitted, .linux, "2031-05-06T10:00:00Z", slot: "linux-1"),
            lifecycle(.started, .linux, "2031-05-06T10:01:00Z", slot: "linux-1"),
            lifecycle(.runnerLaunched, .linux, "2031-05-06T10:01:40Z", slot: "linux-1"),
            lifecycle(.exited, .linux, "2031-05-06T10:30:00Z", slot: "linux-1"),
            lifecycle(.deleted, .linux, "2031-05-06T10:30:20Z", slot: "linux-1"),
            lifecycle(.admitted, .linux, "2031-05-06T10:30:20Z", slot: "linux-1"),
            lifecycle(.started, .linux, "2031-05-06T10:33:20Z", slot: "linux-1"),
            // This guest never confirmed its runner, so it gives no readiness time.
            lifecycle(.exited, .linux, "2031-05-06T10:40:00Z", slot: "linux-1"),
            lifecycle(.deleteFailed, .linux, "2031-05-06T10:41:00Z", slot: "linux-1"),
            lifecycle(.admitted, .linux, "2031-05-06T10:41:00Z", slot: "linux-2"),
            lifecycle(.cloneFailed, .linux, "2031-05-06T10:41:05Z", slot: "linux-2"),
            lifecycle(.fleetStopped, .linux, "2031-05-06T11:00:00Z")
        ] {
            ledger.record(record)
        }

        let linux = JobHistoryReport(ledger: ledger, now: now)[.linux].availability
        XCTAssertEqual(linux?.guestStarts, 2)
        XCTAssertEqual(linux?.runnerLaunches, 1)
        XCTAssertEqual(linux?.unconfirmedLaunches, 1)
        XCTAssertEqual(linux?.medianReadiness, 40)
        XCTAssertEqual(linux?.medianProvisioning, 60, "nearest rank of 60 s and 180 s")
        XCTAssertEqual(linux?.medianRecycle, 20)
        XCTAssertEqual(linux?.cloneFailures, 1)
        XCTAssertEqual(linux?.deleteFailures, 1)
        XCTAssertNil(JobHistoryReport(ledger: ledger, now: now)[.macOS].availability?.medianReadiness)
    }

    func testResourceSamplesKeepHourlyPeaksAndSayHowManyWereTaken() {
        let now = date("2031-05-06T13:00:00Z")
        var ledger = JobHistoryLedger(host: "test-host", recordingSince: date("2031-05-06T09:00:00Z"))
        ledger.recordResources(sample(.normal, swap: 1, mac: 10, linux: 2), at: date("2031-05-06T10:05:00Z"))
        ledger.recordResources(sample(.warning, swap: 3, mac: 18, linux: nil), at: date("2031-05-06T10:40:00Z"))
        ledger.recordResources(sample(.normal, swap: nil, mac: nil, linux: 6), at: date("2031-05-06T11:10:00Z"))

        XCTAssertEqual(ledger.resources.count, 2, "one compact entry per hour")
        let peaks = try? XCTUnwrap(JobHistoryReport(ledger: ledger, now: now).resources)
        XCTAssertEqual(peaks?.samples, 3)
        XCTAssertEqual(peaks?.worstPressure, .warning)
        XCTAssertEqual(peaks?.swapPeakBytes, 3 * gib)
        XCTAssertEqual(peaks?.swapUnreadSamples, 1)
        XCTAssertEqual(peaks?.cloneGrowthPeakBytes[.macOS], 18 * gib)
        XCTAssertEqual(peaks?.cloneGrowthPeakBytes[.linux], 6 * gib)
        XCTAssertEqual(peaks?.unmeasuredClones, 0)
        XCTAssertEqual(peaks?.first, date("2031-05-06T10:05:00Z"))
        XCTAssertEqual(peaks?.last, date("2031-05-06T11:10:00Z"))
        XCTAssertNil(JobHistoryReport(ledger: JobHistoryLedger(host: "test-host", recordingSince: now), now: now).resources)
    }

    func testSampleReadsOnlyManagedClonesAndCountsUnmeasuredOnes() {
        let snapshot = HostSnapshot(
            physicalCPUCount: 18,
            physicalMemoryBytes: 36 * gib,
            memoryPressure: .critical,
            guests: .known([
                RunningGuest(vmDirectory: "/tart/vms/mac-1", spec: GuestSpec(os: .macOS, cpuCount: 3, memoryBytes: 4 * gib), writtenBytes: 9 * gib),
                RunningGuest(vmDirectory: "/tart/vms/linux-1", spec: GuestSpec(os: .linux, cpuCount: 2, memoryBytes: 4 * gib)),
                RunningGuest(vmDirectory: "/elsewhere/vm", spec: GuestSpec(os: .linux, cpuCount: 2, memoryBytes: 4 * gib), writtenBytes: 50 * gib)
            ]),
            storage: [:],
            managedVirtualMachinesDirectory: "/tart/vms",
            template: GuestSpec(os: .linux, cpuCount: 2, memoryBytes: 4 * gib),
            swapUsedBytes: 2 * gib
        )
        let sample = ResourceSample(snapshot)
        XCTAssertEqual(sample.pressure, .critical)
        XCTAssertEqual(sample.swapUsedBytes, 2 * gib)
        XCTAssertEqual(sample.cloneGrowthBytes, [.macOS: 9 * gib])
        XCTAssertEqual(sample.unmeasuredClones, 1)
        let withoutManual = ResourceSample(snapshot, excluding: ["/tart/vms/mac-1", "/tart/vms/linux-1"])
        XCTAssertEqual(withoutManual.cloneGrowthBytes, [:], "a persistent manual machine in the runner library is not a runner clone")
        XCTAssertEqual(withoutManual.unmeasuredClones, 0)
    }

    func testResourceSamplesExpireWithTheWindowAndOlderFilesStillLoad() throws {
        var ledger = JobHistoryLedger(host: "test-host", recordingSince: date("2031-04-01T00:00:00Z"))
        ledger.recordResources(sample(.normal, swap: 1, mac: 1, linux: 1), at: date("2031-04-10T00:00:00Z"))
        ledger.recordResources(sample(.normal, swap: 1, mac: 1, linux: 1), at: date("2031-06-20T00:00:00Z"))
        ledger.expire(now: date("2031-06-30T00:00:00Z"))
        XCTAssertEqual(ledger.resources.map(\.hour), [date("2031-06-20T00:00:00Z")])

        let encoded = try JSONEncoder().encode(JobHistoryLedger(host: "test-host", recordingSince: date("2031-04-01T00:00:00Z")))
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        object["resources"] = nil
        let older = try JSONDecoder().decode(JobHistoryLedger.self, from: JSONSerialization.data(withJSONObject: object))
        XCTAssertEqual(older.resources, [])
    }

    private let gib: UInt64 = 1 << 30

    private func sample(_ pressure: MemoryPressure, swap: UInt64?, mac: UInt64?, linux: UInt64?) -> ResourceSample {
        var growth: [RunnerPool: UInt64] = [:]
        growth[.macOS] = mac.map { $0 * gib }
        growth[.linux] = linux.map { $0 * gib }
        return ResourceSample(pressure: pressure, swapUsedBytes: swap.map { $0 * gib }, cloneGrowthBytes: growth, unmeasuredClones: 0)
    }
}
