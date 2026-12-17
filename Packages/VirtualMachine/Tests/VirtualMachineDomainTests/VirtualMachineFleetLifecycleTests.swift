@testable import VirtualMachineDomain
import XCTest

@MainActor
final class VirtualMachineFleetLifecycleTests: XCTestCase {
    func testZeroCountStaysStopped() async throws {
        let host = FakeHost()
        let fleet = makeFleet(host: host, admission: SpyAdmission(host: host))

        XCTAssertFalse(fleet.start(numberOfMachines: 0))
        fleet.stop()
        try await Task.sleep(for: .milliseconds(20))

        XCTAssertFalse(fleet.isStarted)
        XCTAssertFalse(fleet.isStopping)
        XCTAssertEqual(host.events, [])
    }

    func testCountAboveTheLimitStartsNothing() async throws {
        let host = FakeHost()
        let fleet = makeFleet(host: host, admission: SpyAdmission(host: host), maximumNumberOfMachines: 2)

        XCTAssertFalse(fleet.start(numberOfMachines: 3))
        XCTAssertFalse(fleet.start(numberOfMachines: -1))
        try await Task.sleep(for: .milliseconds(20))

        XCTAssertFalse(fleet.isStarted)
        XCTAssertEqual(host.events, [])
    }

    func testRestartAfterImmediateStopWaitsForTheOldCloneToBeDeleted() async throws {
        let host = FakeHost()
        let admission = HostCapacityAdmission(snapshotProvider: FakeSnapshotProvider(.dedicated()), logger: SilentLogger())
        let fleet = makeFleet(host: host, admission: admission)
        fleet.start(numberOfMachines: 1)
        try await waitUntil { host.running == ["fleet-1"] }

        host.hold("delete")
        fleet.stopImmediately()
        XCTAssertTrue(fleet.start(numberOfMachines: 1))
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(host.events.filter { $0 == "clone fleet-1" }.count, 1, "The successor cloned before the old clone was deleted")

        host.resume("delete")
        try await waitUntil { host.running == ["fleet-1"] && host.events.filter { $0 == "clone fleet-1" }.count == 2 }
        try await Task.sleep(for: .milliseconds(30))

        XCTAssertEqual(host.events.filter { $0 == "delete fleet-1" }.count, 1, "The old task deleted its successor's clone")
        XCTAssertTrue(fleet.isStarted)
        let reserved = await admission.reservedSlots
        XCTAssertEqual(reserved, ["fleet-1"], "The old task released its successor's reservation")
        fleet.stopImmediately()
        try await waitUntil { host.events.filter { $0 == "delete fleet-1" }.count == 2 }
        try await waitUntil { await admission.reservedSlots.isEmpty }
    }

    func testStaleReleaseDoesNotFreeANewerClaimOnTheSameSlot() async throws {
        let admission = HostCapacityAdmission(snapshotProvider: FakeSnapshotProvider(.dedicated()), logger: SilentLogger())
        let old = try await admission.admit(slot: "fleet-1")
        let new = try await admission.admit(slot: "fleet-1")

        await admission.release(old)
        var reserved = await admission.reservedSlots
        XCTAssertEqual(reserved, ["fleet-1"])

        await admission.release(new)
        reserved = await admission.reservedSlots
        XCTAssertEqual(reserved, [])
    }

    func testImmediateStopDuringACloneDeletesThatCloneBeforeReleasing() async throws {
        let host = FakeHost()
        let fleet = makeFleet(host: host, admission: SpyAdmission(host: host))
        host.hold("clone")
        fleet.start(numberOfMachines: 1)
        try await waitUntil { host.events == ["admit fleet-1"] }

        fleet.stopImmediately()
        host.resume("clone")
        try await waitUntil { host.events.count == 4 }
        try await Task.sleep(for: .milliseconds(20))

        XCTAssertEqual(host.events, ["admit fleet-1", "clone fleet-1", "delete fleet-1", "release fleet-1"])
        XCTAssertTrue(host.running.isEmpty)
    }

    func testImmediateStopWhileHeldStartsNothingAndClearsTheHold() async throws {
        let host = FakeHost()
        var pressured = HostSnapshot.dedicated()
        pressured.memoryPressure = .critical
        let admission = HostCapacityAdmission(
            snapshotProvider: FakeSnapshotProvider(pressured),
            logger: SilentLogger(),
            sleep: { _ in try await Task.sleep(for: .milliseconds(2)) }
        )
        let fleet = makeFleet(host: host, admission: admission)
        fleet.start(numberOfMachines: 2)
        try await waitUntil { fleet.heldStarts.count == 2 }

        fleet.stopImmediately()
        try await Task.sleep(for: .milliseconds(30))

        XCTAssertFalse(fleet.isStarted)
        XCTAssertEqual(fleet.heldStarts, [:])
        XCTAssertEqual(host.events, [])
        let reserved = await admission.reservedSlots
        XCTAssertEqual(reserved, [])
    }

    func testDrainStopsASlotThatIsWaitingToRetry() async throws {
        let host = FakeHost()
        host.failingClones = 1
        let fleet = makeFleet(host: host, admission: SpyAdmission(host: host)) { _ in
            try await Task.sleep(for: .seconds(60))
        }
        fleet.start(numberOfMachines: 1)
        try await waitUntil { host.events.contains("release fleet-1") }
        try await Task.sleep(for: .milliseconds(10))

        fleet.stop()

        try await waitUntil(timeout: .seconds(1)) { !fleet.isStarted }
        XCTAssertEqual(host.events.filter { $0.hasPrefix("clone") }, ["clone failed fleet-1"])
    }

    func testRepeatedStartsAndStopsLeaveNoGuestsOrReservations() async throws {
        let host = FakeHost()
        let admission = HostCapacityAdmission(snapshotProvider: FakeSnapshotProvider(.dedicated()), logger: SilentLogger())
        let fleet = makeFleet(host: host, admission: admission)
        for cycle in 0 ..< 15 {
            fleet.start(numberOfMachines: 2)
            if cycle % 3 == 0 {
                try await waitUntil { host.running.count == 2 }
            } else {
                try await Task.sleep(for: .milliseconds(Double(cycle % 4)))
            }
            if cycle % 2 == 0 {
                fleet.stopImmediately()
            } else {
                fleet.stop()
                // A guest cloned just before the drain boots and runs its job before the slot stops.
                try await waitUntil {
                    for name in host.running {
                        host.finish(name)
                    }
                    return !fleet.isStarted
                }
            }
        }
        try await waitUntil { host.running.isEmpty }
        try await waitUntil { await admission.reservedSlots.isEmpty }
        try await Task.sleep(for: .milliseconds(30))

        let clones = host.events.filter { $0.hasPrefix("clone ") }
        let deletes = host.events.filter { $0.hasPrefix("delete ") }
        XCTAssertEqual(clones.count, deletes.count)
        for name in ["fleet-1", "fleet-2"] {
            let lifecycle = host.events.filter { $0 == "clone \(name)" || $0 == "delete \(name)" }
            for (index, event) in lifecycle.enumerated() {
                XCTAssertEqual(event, index.isMultiple(of: 2) ? "clone \(name)" : "delete \(name)", "Overlapping guests in \(name): \(lifecycle)")
            }
        }
    }
}

private extension VirtualMachineFleetLifecycleTests {
    func makeFleet(
        host: FakeHost,
        admission: VirtualMachineStartAdmission,
        maximumNumberOfMachines: Int = 2,
        sleep: @escaping (Duration) async throws -> Void = { _ in }
    ) -> VirtualMachineFleet {
        VirtualMachineFleet(
            logger: SilentLogger(),
            admission: admission,
            baseVirtualMachine: FakeVirtualMachine(name: "fleet", host: host),
            maximumNumberOfMachines: maximumNumberOfMachines,
            sleep: sleep
        )
    }
}
