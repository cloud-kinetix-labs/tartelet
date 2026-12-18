@testable import HistoryDomain
import VirtualMachineDomain
import XCTest

/// Every branch of the lifecycle replay, with hand-computed values: clipping at both window edges, unsorted input,
/// records after the window, a restart without a stop closed at the last record, and launch and cleanup evidence.
final class PoolAvailabilityTests: XCTestCase {
    func testReplayClipsToTheWindowAndClosesADiscontinuityAtTheLastRecord() {
        let base = Date(timeIntervalSince1970: 1_000_000)
        func record(_ offset: TimeInterval, _ kind: VirtualMachineLifecycleEvent.Kind, _ slot: String? = nil) -> LifecycleRecord {
            LifecycleRecord(date: base + offset, pool: .linux, event: VirtualMachineLifecycleEvent(kind: kind, slot: slot, template: "template"))
        }
        let records = [
            record(1_200, .fleetStopped),
            record(0, .fleetStarted),
            record(20, .cloneFailed, "z"),
            record(50, .held, "a"),
            record(150, .admitted, "a"),
            record(160, .cloneFailed, "b"),
            record(200, .started, "a"),
            record(260, .runnerLaunched, "a"),
            record(270, .runnerLaunched, "a"),
            record(500, .exited, "a"),
            record(530, .deleteFailed, "a"),
            record(600, .started, "c"),
            record(700, .fleetStarted),
            record(750, .started, "d"),
            record(900, .exited, "d"),
            record(950, .deleted, "d")
        ].reversed()
        let availability = PoolAvailability(Array(records), span: DateInterval(start: base + 100, duration: 900))

        XCTAssertEqual(availability.onlineSeconds, 800, "100…600 closed at the last record before the restart, then 700…1000")
        XCTAssertEqual(availability.offlineSeconds, 100)
        XCTAssertEqual(availability.discontinuities, 1)
        XCTAssertEqual(availability.heldSeconds, 50, "held from 50 is clipped to the window start")
        XCTAssertEqual(availability.provisioningSeconds, 50)
        XCTAssertEqual(availability.guestSeconds, 450, "a runs 300 s, c is closed at its own start, d runs 150 s")
        XCTAssertEqual(availability.cleanupSeconds, 80)
        XCTAssertEqual(availability.guestStarts, 3)
        XCTAssertEqual(availability.runnerLaunches, 1, "a repeated launch acknowledgement counts once")
        XCTAssertEqual(availability.unconfirmedLaunches, 1)
        XCTAssertEqual(availability.cloneFailures, 1, "a failure before the window is not counted")
        XCTAssertEqual(availability.deleteFailures, 1)
        XCTAssertEqual(availability.medianProvisioning, 50)
        XCTAssertEqual(availability.medianReadiness, 60)
        XCTAssertEqual(availability.medianRecycle, 30)
    }
}
