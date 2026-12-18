@testable import VirtualMachineDomain
import XCTest

final class CPUOvercommitTests: XCTestCase {
    private let busy = GuestSpec(os: .other, cpuCount: 6, memoryBytes: 1 << 30)

    private func snapshot() -> HostSnapshot {
        HostSnapshot.dedicated(guests: (1 ... 4).map { .external("busy-\($0)", busy) })
    }

    private func decision(overcommit: Int) -> CapacityDecision {
        CapacityPolicy(cpuOvercommit: overcommit).evaluate(snapshot(), committed: [], proposed: [.linux])
    }

    func testGuestsAlreadyPromisingMoreCPUsThanTheHostHasHoldAStartByDefault() {
        guard case let .hold(reasons) = decision(overcommit: 1) else {
            return XCTFail("24 virtual CPUs on 18 cores must hold a start")
        }
        XCTAssertTrue(reasons.contains { $0.description.hasPrefix("Reserve breached: CPU needs 30 cores") }, "\(reasons)")
    }

    func testOversubscriptionRaisesTheBudgetByThatFactorAndNoFurther() {
        XCTAssertNotEqual(decision(overcommit: 1), .admit)
        XCTAssertEqual(decision(overcommit: 2), .admit, "30 of 36 virtual CPUs")
        let tooMany = HostSnapshot.dedicated(guests: (1 ... 8).map { .external("busy-\($0)", busy) })
        XCTAssertNotEqual(CapacityPolicy(cpuOvercommit: 2).evaluate(tooMany, committed: [], proposed: [.linux]), .admit)
        XCTAssertEqual(CapacityPolicy(cpuOvercommit: 3).evaluate(tooMany, committed: [], proposed: [.linux]), .admit, "54 of 54")
    }

    func testAFactorBelowOneIsTakenAsOne() {
        XCTAssertEqual(decision(overcommit: 0), decision(overcommit: 1))
        XCTAssertEqual(decision(overcommit: -3), decision(overcommit: 1))
    }

    func testMemoryIsNeverOversubscribed() {
        var small = HostSnapshot.dedicated(guests: [.external("big", GuestSpec(os: .other, cpuCount: 1, memoryBytes: 30 << 30))])
        small.physicalMemoryBytes = 36 << 30
        guard case let .hold(reasons) = CapacityPolicy(cpuOvercommit: 4).evaluate(small, committed: [], proposed: [.linux]) else {
            return XCTFail("memory must still hold the start")
        }
        XCTAssertTrue(reasons.contains { $0.description.contains("memory needs") }, "\(reasons)")
    }

    func testAdmissionReadsTheFactorAgainForEveryStart() async throws {
        let factor = Box(1)
        let admission = HostCapacityAdmission(
            snapshotProvider: FakeSnapshotProvider(snapshot()),
            limits: { CapacityLimits(cpuOvercommit: factor.value) },
            logger: SilentLogger()
        )
        do {
            _ = try await admission.admitNow(slot: "example", spec: .linux)
            XCTFail("held at 1x")
        } catch is CapacityRefusal {}
        factor.value = 2
        _ = try await admission.admitNow(slot: "example", spec: .linux)
        XCTAssertEqual(admission.policy.cpuOvercommit, 2)
    }
}

private final class Box: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Int

    init(_ value: Int) {
        stored = value
    }

    var value: Int {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}
