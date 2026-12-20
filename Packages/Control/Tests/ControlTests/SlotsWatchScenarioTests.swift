import ControlData
import Foundation
import XCTest

/// What an app with nothing to watch costs: the control service's slots watch must not read the host while no plan is
/// pending, because each host read starts a `ps` and probes the guests.
@MainActor
final class SlotsWatchScenarioTests: XCTestCase {
    private var rig: SlotRig?

    override func tearDown() async throws {
        rig?.stopServer()
        rig = nil
        try await super.tearDown()
    }

    private func started() async throws -> (SlotRig, HostReads) {
        let rig = try await SlotRig()
        let reads = HostReads()
        let counted = rig.world.macOSGuests
        rig.world.macOSGuests = {
            reads.count += 1
            return counted()
        }
        rig.startServer()
        self.rig = rig
        // The app builds its control service at launch, which starts the slots watch; the rig builds it on the first request.
        _ = rig.world.service
        return (rig, reads)
    }

    func testAnAppWithNoPlanNeverReadsTheHostWhileItIdles() async throws {
        let (_, reads) = try await started()
        try await Task.sleep(for: .milliseconds(2_600))
        XCTAssertEqual(reads.count, 0, "no plan means nothing to judge, so no host read")
    }

    func testAPlanThatHasSettledIsNotReadAgainWhileTheAppIdles() async throws {
        let (rig, reads) = try await started()
        try await rig.standardSetup()
        let settled = try await rig.run("slots")
        XCTAssertEqual(settled.state, "settled")
        try await Task.sleep(for: .milliseconds(1_500))
        let before = reads.count

        try await Task.sleep(for: .milliseconds(2_600))
        XCTAssertEqual(reads.count, before, "a settled plan stays settled, so the watch has nothing to read")
    }
}

@MainActor
private final class HostReads {
    var count = 0
}
