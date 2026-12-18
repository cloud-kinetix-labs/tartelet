@testable import VirtualMachineDomain
import XCTest

@MainActor
final class VirtualMachineFleetAdmissionTests: XCTestCase {
    func testFirstStartsAndReplacementsAreAdmittedBeforeCloning() async throws {
        let host = FakeHost()
        let admission = SpyAdmission(host: host)
        let fleet = VirtualMachineFleet(logger: SilentLogger(), admission: admission, baseVirtualMachine: FakeVirtualMachine(name: "fleet", host: host))
        fleet.start(numberOfMachines: 2)
        try await waitUntil { host.events.filter { $0.hasPrefix("clone") }.count == 2 }
        host.finish("fleet-1")
        try await waitUntil { host.events.filter { $0.hasPrefix("clone") }.count == 3 }
        fleet.stopImmediately()
        let slotOne = host.events.filter { $0.hasSuffix("fleet-1") }
        XCTAssertEqual(Array(slotOne.prefix(6)), [
            "admit fleet-1", "clone fleet-1", "delete fleet-1", "release fleet-1", "admit fleet-1", "clone fleet-1"
        ])
        XCTAssertEqual(host.events.filter { $0.hasSuffix("fleet-2") }.prefix(2), ["admit fleet-2", "clone fleet-2"])
    }

    func testFailedCloneReleasesItsReservationBeforeRetrying() async throws {
        let host = FakeHost()
        host.failingClones = 1
        let retryAtOnce: (Duration) async throws -> Void = { _ in }
        let fleet = VirtualMachineFleet(
            logger: SilentLogger(),
            admission: SpyAdmission(host: host),
            baseVirtualMachine: FakeVirtualMachine(name: "fleet", host: host),
            sleep: retryAtOnce
        )
        fleet.start(numberOfMachines: 1)
        try await waitUntil { host.events.contains("clone fleet-1") }
        fleet.stopImmediately()
        XCTAssertEqual(Array(host.events.prefix(5)), [
            "admit fleet-1", "clone failed fleet-1", "release fleet-1", "admit fleet-1", "clone fleet-1"
        ])
    }

    func testReplacementDuringMemoryPressureIsHeldWhileRunningJobContinues() async throws {
        let host = FakeHost()
        let provider = FakeSnapshotProvider(.dedicated())
        let admission = HostCapacityAdmission(snapshotProvider: provider, logger: SilentLogger()) { _ in
            try await Task.sleep(for: .milliseconds(2))
        }
        let fleet = VirtualMachineFleet(logger: SilentLogger(), admission: admission, baseVirtualMachine: FakeVirtualMachine(name: "fleet", host: host))
        fleet.start(numberOfMachines: 2)
        try await waitUntil { host.running == ["fleet-1", "fleet-2"] }
        var pressured = HostSnapshot.dedicated()
        pressured.memoryPressure = .warning
        await provider.set(pressured)
        host.finish("fleet-1")
        try await waitUntil { fleet.heldStarts["fleet-1"] == [.memoryPressure(.warning)] }
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(host.running, ["fleet-2"])
        XCTAssertFalse(host.events.contains("delete fleet-2"))
        XCTAssertEqual(host.events.filter { $0 == "clone fleet-1" }.count, 1)
        let reserved = await admission.reservedSlots
        XCTAssertEqual(reserved, ["fleet-2"])
        await provider.set(.dedicated())
        try await waitUntil { host.running == ["fleet-1", "fleet-2"] }
        XCTAssertNil(fleet.heldStarts["fleet-1"])
        fleet.stopImmediately()
    }

    func testGracefulStopCancelsHeldStartsAndLetsRunningJobsFinish() async throws {
        let host = FakeHost()
        var snapshot = HostSnapshot.dedicated()
        snapshot.physicalMemoryBytes = 16 * .gib
        let admission = HostCapacityAdmission(snapshotProvider: FakeSnapshotProvider(snapshot), logger: SilentLogger()) { _ in
            try await Task.sleep(for: .milliseconds(2))
        }
        let fleet = VirtualMachineFleet(logger: SilentLogger(), admission: admission, baseVirtualMachine: FakeVirtualMachine(name: "fleet", host: host))
        fleet.start(numberOfMachines: 2)
        try await waitUntil { host.running.count == 1 && !fleet.heldStarts.isEmpty }
        fleet.stop()
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(host.running.count, 1)
        XCTAssertTrue(fleet.isStarted)
        host.finish(host.running.first ?? "")
        try await waitUntil { !fleet.isStarted }
        XCTAssertEqual(host.events.filter { $0.hasPrefix("clone") }.count, 1)
        let reserved = await admission.reservedSlots
        XCTAssertEqual(reserved, [])
    }
}

final class FakeHost: @unchecked Sendable {
    private let lock = NSLock()
    private var storedEvents: [String] = []
    private var storedRunning: Set<String> = []
    private var finished: Set<String> = []
    private var storedFailingClones = 0
    private var heldOperations: Set<String> = []
    private var storedFailingClonePrefix: String?

    var events: [String] {
        lock.withLock { storedEvents }
    }
    var running: Set<String> {
        lock.withLock { storedRunning }
    }
    var failingClones: Int {
        get { lock.withLock { storedFailingClones } }
        set { lock.withLock { storedFailingClones = newValue } }
    }

    func record(_ event: String) {
        lock.withLock { storedEvents.append(event) }
    }

    func finish(_ name: String) {
        lock.withLock { _ = finished.insert(name) }
    }

    /// Makes clones or deletes ("clone", "delete") wait until `resume` is called.
    func hold(_ operation: String) {
        lock.withLock { _ = heldOperations.insert(operation) }
    }

    func resume(_ operation: String) {
        lock.withLock { _ = heldOperations.remove(operation) }
    }

    private func waitWhileHeld(_ operation: String) async {
        while lock.withLock({ heldOperations.contains(operation) }) {
            try? await Task.sleep(for: .milliseconds(2))
        }
    }

    func delete(_ name: String) async {
        await waitWhileHeld("delete")
        record("delete \(name)")
    }

    /// Every clone whose name starts with the prefix fails.
    var failingClonePrefix: String? {
        get { lock.withLock { storedFailingClonePrefix } }
        set { lock.withLock { storedFailingClonePrefix = newValue } }
    }

    func clone(_ name: String) async throws {
        await waitWhileHeld("clone")
        let fails = lock.withLock {
            if let prefix = storedFailingClonePrefix, name.hasPrefix(prefix) {
                return true
            }
            guard storedFailingClones > 0 else {
                return false
            }
            storedFailingClones -= 1
            return true
        }
        record(fails ? "clone failed \(name)" : "clone \(name)")
        if fails {
            throw FakeError(message: "clone failed")
        }
    }

    func run(_ name: String) async throws {
        lock.withLock { _ = storedRunning.insert(name) }
        defer {
            lock.withLock {
                _ = storedRunning.remove(name)
                _ = finished.remove(name)
            }
        }
        while !lock.withLock({ finished.contains(name) }) {
            try await Task.sleep(for: .milliseconds(2))
        }
    }
}

struct FakeVirtualMachine: VirtualMachine {
    let name: String
    let host: FakeHost
    var canStart: Bool { true }

    func start() async throws {
        try await host.run(name)
    }

    func clone(named newName: String) async throws -> VirtualMachine {
        try await host.clone(newName)
        return Self(name: newName, host: host)
    }

    func delete() async throws {
        await host.delete(name)
    }

    func getIPAddress() async throws -> String {
        "192.168.64.2"
    }
}

final class SpyAdmission: VirtualMachineStartAdmission, @unchecked Sendable {
    let host: FakeHost

    init(host: FakeHost) {
        self.host = host
    }

    func admit(
        slot: String,
        template: String,
        onHold: @escaping @Sendable ([CapacityHoldReason]) -> Void
    ) async throws -> AdmissionClaim {
        host.record("admit \(slot)")
        return AdmissionClaim(slot: slot)
    }

    func release(_ claim: AdmissionClaim) async {
        host.record("release \(claim.slot)")
    }
}
