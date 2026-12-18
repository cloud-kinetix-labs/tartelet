@testable import VirtualMachineDomain
import XCTest

final class StartPressureTests: XCTestCase {
    private func decision(_ pressure: MemoryPressure, highest: MemoryPressure) -> CapacityDecision {
        var snapshot = HostSnapshot.dedicated()
        snapshot.memoryPressure = pressure
        return CapacityPolicy(highestStartPressure: highest).evaluate(snapshot, committed: [], proposed: [.linux])
    }

    func testTheDefaultStillHoldsAnythingAboveNormal() {
        XCTAssertEqual(CapacityPolicy().highestStartPressure, .normal)
        XCTAssertEqual(decision(.normal, highest: .normal), .admit)
        XCTAssertEqual(decision(.warning, highest: .normal), .hold([.memoryPressure(.warning)]))
        XCTAssertEqual(decision(.critical, highest: .normal), .hold([.memoryPressure(.critical)]))
    }

    func testWarningAdmitsAtNormalAndWarningButNotCritical() {
        XCTAssertEqual(decision(.normal, highest: .warning), .admit)
        XCTAssertEqual(decision(.warning, highest: .warning), .admit)
        XCTAssertEqual(decision(.critical, highest: .warning), .hold([.memoryPressure(.critical)]))
    }

    func testCriticalPressureHoldsEvenWhenCriticalIsSetAsTheLimit() {
        XCTAssertEqual(decision(.critical, highest: .critical), .hold([.memoryPressure(.critical)]))
        XCTAssertEqual(decision(.warning, highest: .critical), .admit)
    }

    func testAnEstimateWithNoGuestsToProposeStillReportsThePressureCondition() {
        var snapshot = HostSnapshot.dedicated()
        snapshot.memoryPressure = .warning
        XCTAssertEqual(CapacityPolicy().conditions(snapshot), [.memoryPressure(.warning)])
        XCTAssertEqual(CapacityPolicy(highestStartPressure: .warning).conditions(snapshot), [])
    }

    func testAdmissionReadsTheLimitAgainForEveryStartSoAChangedSettingAppliesAtOnce() async throws {
        var snapshot = HostSnapshot.dedicated()
        snapshot.memoryPressure = .warning
        let limit = LockedValue<MemoryPressure>(.normal)
        let admission = HostCapacityAdmission(
            snapshotProvider: FakeSnapshotProvider(snapshot),
            limits: { CapacityLimits(highestStartPressure: limit.value) },
            logger: SilentLogger()
        )
        do {
            _ = try await admission.admitNow(slot: "example", spec: .linux)
            XCTFail("warning holds a start while the limit is normal")
        } catch let refusal as CapacityRefusal {
            XCTAssertEqual(refusal.reasons, [.memoryPressure(.warning)])
        }
        limit.value = .warning
        _ = try await admission.admitNow(slot: "example", spec: .linux)
        let policy = admission.policy
        XCTAssertEqual(policy.highestStartPressure, .warning)
        snapshot.memoryPressure = .critical
        let critical = HostCapacityAdmission(
            snapshotProvider: FakeSnapshotProvider(snapshot),
            limits: { CapacityLimits(highestStartPressure: .warning) },
            logger: SilentLogger()
        )
        do {
            _ = try await critical.admitNow(slot: "example", spec: .linux)
            XCTFail("critical always holds a start")
        } catch let refusal as CapacityRefusal {
            XCTAssertEqual(refusal.reasons, [.memoryPressure(.critical)])
        }
    }

    func testPressureLevelsAreOrdered() {
        XCTAssertLessThan(MemoryPressure.normal, .warning)
        XCTAssertLessThan(MemoryPressure.warning, .critical)
    }
}

private final class LockedValue<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value

    init(_ value: Value) {
        stored = value
    }

    var value: Value {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}
