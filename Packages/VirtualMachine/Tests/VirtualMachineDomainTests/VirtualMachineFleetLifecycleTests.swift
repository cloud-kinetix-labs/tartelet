@testable import VirtualMachineDomain
import XCTest

@MainActor
final class VirtualMachineFleetLifecycleTests: XCTestCase {
    func testRecordsProvisioningAvailabilityAndCleanupOfEachRecycledGuest() async throws {
        let host = FakeHost()
        let recorder = LifecycleSpy()
        let fleet = VirtualMachineFleet(
            logger: SilentLogger(),
            admission: SpyAdmission(host: host),
            baseVirtualMachine: FakeVirtualMachine(name: "fleet", host: host),
            recordLifecycle: recorder.record
        )
        fleet.start(numberOfMachines: 1)
        try await waitUntil { host.running == ["fleet-1"] }
        host.finish("fleet-1")
        try await waitUntil { recorder.kinds(of: "fleet-1").filter { $0 == .started }.count == 2 }
        fleet.stop()
        host.finish("fleet-1")
        try await waitUntil { !fleet.isStarted }

        XCTAssertEqual(recorder.kinds(of: nil), [.fleetStarted, .fleetStopped])
        XCTAssertEqual(recorder.kinds(of: "fleet-1"), [
            .admitted, .started, .exited, .deleted,
            .admitted, .started, .exited, .deleted
        ])
        XCTAssertEqual(Set(recorder.events.map(\.template)), ["fleet"])
        XCTAssertEqual(recorder.events.first { $0.kind == .fleetStarted }?.detail, "1")
    }

    func testRecordsHeldStartsAndFailedClonesWithoutCountingThemAsAvailable() async throws {
        let host = FakeHost()
        host.failingClones = 1
        let recorder = LifecycleSpy()
        let fleet = VirtualMachineFleet(
            logger: SilentLogger(),
            admission: HoldingOnceAdmission(host: host),
            baseVirtualMachine: FakeVirtualMachine(name: "fleet", host: host),
            sleep: { _ in },
            recordLifecycle: recorder.record
        )
        fleet.start(numberOfMachines: 1)
        try await waitUntil { host.running == ["fleet-1"] }
        fleet.stopImmediately()
        try await waitUntil { recorder.kinds(of: "fleet-1").contains(.deleted) }

        XCTAssertEqual(Array(recorder.kinds(of: "fleet-1").prefix(4)), [.held, .admitted, .cloneFailed, .held])
        XCTAssertEqual(recorder.events.first { $0.kind == .held }?.detail, "Memory pressure is warning")
        XCTAssertEqual(recorder.kinds(of: nil), [.fleetStarted, .fleetStopped])
    }
}

private final class LifecycleSpy: @unchecked Sendable {
    private(set) var events: [VirtualMachineLifecycleEvent] = []

    func record(_ event: VirtualMachineLifecycleEvent) {
        events.append(event)
    }

    func kinds(of slot: String?) -> [VirtualMachineLifecycleEvent.Kind] {
        events.filter { $0.slot == slot }.map(\.kind)
    }
}

private final class HoldingOnceAdmission: VirtualMachineStartAdmission, @unchecked Sendable {
    let host: FakeHost

    init(host: FakeHost) {
        self.host = host
    }

    func admit(
        slot: String,
        template: String,
        onHold: @escaping @Sendable ([CapacityHoldReason]) -> Void
    ) async throws -> AdmissionClaim {
        onHold([.memoryPressure(.warning)])
        try await Task.sleep(for: .milliseconds(5))
        host.record("admit \(slot)")
        return AdmissionClaim(slot: slot)
    }

    func release(_ claim: AdmissionClaim) async {
        host.record("release \(claim.slot)")
    }
}
