import VirtualMachineDomain
import XCTest

final class CapacityPolicyTests: XCTestCase {
    private let policy = CapacityPolicy()

    func testAdmitsGuestThatFitsDedicatedHost() {
        let snapshot = HostSnapshot.dedicated()
        XCTAssertEqual(policy.evaluate(snapshot, committed: [], proposed: [.mac]), .admit)
    }

    func testTwoExternalMacGuestsBlockAnotherMacWhenCPUAndMemoryAreFree() {
        let snapshot = HostSnapshot.dedicated(guests: [.external("qa-1", .mac), .external("qa-2", .mac)])
        let decision = policy.evaluate(snapshot, committed: [], proposed: [.mac])
        XCTAssertEqual(decision.shortfalls.map(\.resource), [.macOSGuests])
        XCTAssertEqual(policy.evaluate(snapshot, committed: [], proposed: [.linux]), .admit)
    }

    func testExternalQEMUGuestSpendsCPUAndMemoryButNoMacSlot() {
        // 36 GiB - 12 GiB reserve - 16 GiB of Mac guests - 8 GiB QEMU guest leaves no room for a 4 GiB Linux guest.
        let qemu = RunningGuest(vmDirectory: "process 700", spec: GuestSpec(os: .other, cpuCount: 6, memoryBytes: 8 * .gib))
        let snapshot = HostSnapshot.dedicated(guests: [.external("qa-1", .qaMac), .external("qa-2", .qaMac), qemu])
        XCTAssertEqual(policy.evaluate(snapshot, committed: [], proposed: [.linux]), .hold([
            .shortfall(CapacityShortfall(resource: .cpu, required: 20, available: 18)),
            .shortfall(CapacityShortfall(resource: .memory, required: 40 * .gib, available: 36 * .gib))
        ]))
        let withoutMacs = HostSnapshot.dedicated(guests: [qemu])
        XCTAssertEqual(policy.evaluate(withoutMacs, committed: [], proposed: [.mac, .mac]), .admit)
    }

    func testCountsReservesExternalGuestsPendingStartsAndProposedGuestOnce() {
        // 36 GiB - 12 GiB reserve - 16 GiB external - 4 GiB pending leaves room for one more Linux guest.
        let snapshot = HostSnapshot.dedicated(guests: [.external("qa-1", .qaMac), .external("qa-2", .qaMac)])
        let pending = [ManagedGuest(name: "fleet-1", spec: .linux)]
        XCTAssertEqual(policy.evaluate(snapshot, committed: pending, proposed: [.linux, .linux]), .hold([
            .shortfall(CapacityShortfall(resource: .memory, required: 40 * .gib, available: 36 * .gib))
        ]))
        XCTAssertEqual(policy.evaluate(snapshot, committed: pending, proposed: [.linux]), .admit)
    }

    func testRunningManagedGuestIsChargedThroughItsReservationOnly() {
        let snapshot = HostSnapshot.dedicated(guests: [.managed("fleet-1", .linux)])
        let committed = [ManagedGuest(name: "fleet-1", spec: .linux)]
        let decision = policy.evaluate(snapshot, committed: committed, proposed: Array(repeating: .linux, count: 5))
        // 14 usable cores: one committed + five proposed Linux guests need 12 cores and 24 GiB.
        XCTAssertEqual(decision, .admit)
    }

    func testUnmanagedGuestInManagedHomeCountsAsExternal() {
        let snapshot = HostSnapshot.dedicated(guests: [.managed("editor-vm", .mac), .managed("fleet-9", .mac)])
        let decision = policy.evaluate(snapshot, committed: [], proposed: [.mac])
        XCTAssertEqual(decision.shortfalls.map(\.resource), [.macOSGuests])
    }

    func testSharedStorageReportsThirtyGiBDeficitForTwoMacAndFourLinux() {
        let shared = StorageLocation(volume: "disk3s5", container: "disk3", containerFreeBytes: 130 * .gib, volumeAvailableBytes: 130 * .gib)
        let startup = StorageLocation(volume: "disk3s6", container: "disk3", containerFreeBytes: 130 * .gib, volumeAvailableBytes: 130 * .gib)
        let snapshot = HostSnapshot.dedicated(storage: [.virtualMachines: shared, .cache: shared, .startup: startup])
        let estimate = policy.estimate(snapshot, committed: [], proposed: [.mac, .mac, .linux, .linux, .linux, .linux])
        let storage = estimate.shortfalls.filter { if case .storage = $0.resource { true } else { false } }
        XCTAssertEqual(storage, [
            CapacityShortfall(
                resource: .storage(device: "disk3", roles: [.virtualMachines, .cache, .startup]),
                required: 160 * .gib,
                available: 130 * .gib
            )
        ])
        XCTAssertEqual(storage.first?.deficit, 30 * .gib)
    }

    func testVirtualMachineAndStartupDemandsAreBudgetedSeparately() {
        let snapshot = HostSnapshot.dedicated(storage: [:])
        XCTAssertEqual(policy.storageDemand(snapshot, committed: [], proposed: [.mac, .mac, .linux, .linux, .linux, .linux]), [
            .virtualMachines: 116 * .gib, .cache: 16 * .gib, .startup: 28 * .gib
        ])
    }

    func testSurplusOnOneDriveCannotCoverDeficitOnAnother() {
        let external = StorageLocation(volume: "disk5s1", container: "disk5", containerFreeBytes: 3_000 * .gib, volumeAvailableBytes: 3_000 * .gib)
        let startup = StorageLocation(volume: "disk3s6", container: "disk3", containerFreeBytes: 20 * .gib, volumeAvailableBytes: 20 * .gib)
        let snapshot = HostSnapshot.dedicated(storage: [.virtualMachines: external, .cache: external, .startup: startup])
        let decision = policy.evaluate(snapshot, committed: [], proposed: [.linux])
        XCTAssertEqual(decision.shortfalls, [
            CapacityShortfall(resource: .storage(device: "disk3", roles: [.startup]), required: 28 * .gib, available: 20 * .gib, isReserveBreached: true)
        ])
    }

    func testVolumeQuotaAppliesEvenWhenContainerHasSpace() {
        let quota = StorageLocation(volume: "disk5s2", container: "disk5", containerFreeBytes: 3_000 * .gib, volumeAvailableBytes: 40 * .gib)
        let other = StorageLocation(volume: "disk5s1", container: "disk5", containerFreeBytes: 3_000 * .gib, volumeAvailableBytes: 3_000 * .gib)
        let snapshot = HostSnapshot.dedicated(storage: [.virtualMachines: quota, .cache: other, .startup: .roomy])
        // The quota leaves 40 GiB, less than 24 GiB of Mac writes plus 20 GiB held free.
        let decision = policy.evaluate(snapshot, committed: [], proposed: [.mac])
        XCTAssertEqual(decision.shortfalls, [
            CapacityShortfall(resource: .storage(device: "disk5s2", roles: [.virtualMachines]), required: 44 * .gib, available: 40 * .gib)
        ])
    }

    func testCountsOnlyOutstandingGrowthOfRunningGuests() {
        let vms = StorageLocation(volume: "disk5s1", container: "disk5", containerFreeBytes: 60 * .gib, volumeAvailableBytes: 60 * .gib)
        let snapshot = HostSnapshot.dedicated(storage: [.virtualMachines: vms, .cache: .roomy, .startup: .roomy])
        let running = ManagedGuest(name: "fleet-1", spec: .mac, writtenBytes: 20 * .gib)
        // Outstanding 4 GiB + new Mac 24 GiB + 20 GiB held free = 48 GiB <= 60 GiB.
        XCTAssertEqual(policy.evaluate(snapshot, committed: [running], proposed: [.mac]), .admit)
        let fresh = ManagedGuest(name: "fleet-1", spec: .mac)
        XCTAssertEqual(policy.evaluate(snapshot, committed: [fresh], proposed: [.mac]).shortfalls.map(\.required), [68 * .gib])
    }

    func testRunningCloneIsChargedOnlyItsMeasuredRemainingGrowth() {
        let vms = StorageLocation(volume: "disk5s1", container: "disk5", containerFreeBytes: 60 * .gib, volumeAvailableBytes: 60 * .gib)
        var running = RunningGuest.managed("fleet-1", .mac)
        running.writtenBytes = 20 * .gib
        let snapshot = HostSnapshot.dedicated(guests: [running], storage: [.virtualMachines: vms, .cache: .roomy, .startup: .roomy])
        let reservation = ManagedGuest(name: "fleet-1", spec: .mac)
        // The 20 GiB already written has left free space: 4 GiB still to come + 24 GiB new Mac + 20 GiB held free.
        XCTAssertEqual(policy.storageDemand(snapshot, committed: [reservation], proposed: [.mac])[.virtualMachines], 48 * .gib)
        XCTAssertEqual(policy.evaluate(snapshot, committed: [reservation], proposed: [.mac]), .admit)
    }

    func testUnmeasuredOrImplausibleGrowthChargesTheFullBudget() {
        let pending = ManagedGuest(name: "fleet-1", spec: .mac)
        let unmeasured = HostSnapshot.dedicated(guests: [.managed("fleet-1", .mac)])
        XCTAssertEqual(policy.storageDemand(unmeasured, committed: [pending], proposed: [])[.virtualMachines], 44 * .gib)
        // More than the budget means the measurement or the budget is wrong, so neither is trusted to lower the charge.
        var overgrown = RunningGuest.managed("fleet-1", .mac)
        overgrown.writtenBytes = 30 * .gib
        let snapshot = HostSnapshot.dedicated(guests: [overgrown])
        XCTAssertEqual(policy.storageDemand(snapshot, committed: [pending], proposed: [])[.virtualMachines], 44 * .gib)
        // An external guest's growth is never credited to a managed reservation.
        var external = RunningGuest.external("fleet-1", .mac)
        external.writtenBytes = 20 * .gib
        let elsewhere = HostSnapshot.dedicated(guests: [external])
        XCTAssertEqual(policy.storageDemand(elsewhere, committed: [pending], proposed: [])[.virtualMachines], 44 * .gib)
    }

    func testMemoryPressureMissingVolumeAndUnknownInventoryHoldWithReasons() {
        var snapshot = HostSnapshot.dedicated()
        snapshot.memoryPressure = .warning
        snapshot.storage[.cache] = nil
        snapshot.guests = .unknown("1 virtual machine is running outside the Tart homes Tartelet can read")
        XCTAssertEqual(policy.evaluate(snapshot, committed: [], proposed: [.linux]), .hold([
            .memoryPressure(.warning),
            .missingVolume(.cache),
            .inventoryUnknown("1 virtual machine is running outside the Tart homes Tartelet can read")
        ]))
    }

    func testBreachedHostReserveIsNamed() {
        let snapshot = HostSnapshot.dedicated(guests: [.external("big", .linux(cpu: 16, memoryGiB: 8))])
        XCTAssertEqual(policy.evaluate(snapshot, committed: [], proposed: [.linux]).shortfalls, [
            CapacityShortfall(resource: .cpu, required: 22, available: 18, isReserveBreached: true)
        ])
    }

    func testEstimateAndSequentialStartsAgreeOnSameSnapshot() {
        let vms = StorageLocation(volume: "disk3s5", container: "disk3", containerFreeBytes: 130 * .gib, volumeAvailableBytes: 130 * .gib)
        let snapshot = HostSnapshot.dedicated(storage: [.virtualMachines: vms, .cache: vms, .startup: vms])
        for count in 0 ... 8 {
            let estimateFits = policy.estimate(snapshot, committed: [], proposed: Array(repeating: .linux, count: count)) == .admit
            var committed: [ManagedGuest] = []
            var startsFit = true
            for index in 0 ..< count {
                guard policy.evaluate(snapshot, committed: committed, proposed: [.linux]) == .admit else {
                    startsFit = false
                    break
                }
                committed.append(ManagedGuest(name: "fleet-\(index)", spec: .linux))
            }
            XCTAssertEqual(estimateFits, startsFit, "count \(count)")
        }
    }
}

extension UInt64 {
    static let gib: UInt64 = 1 << 30
}

extension GuestSpec {
    static let mac = GuestSpec(os: .macOS, cpuCount: 3, memoryBytes: 4 * .gib)
    static let linux = GuestSpec(os: .linux, cpuCount: 2, memoryBytes: 4 * .gib)
    static let qaMac = GuestSpec(os: .macOS, cpuCount: 4, memoryBytes: 8 * .gib)
    static func linux(cpu: Int, memoryGiB: UInt64) -> GuestSpec {
        GuestSpec(os: .linux, cpuCount: cpu, memoryBytes: memoryGiB * .gib)
    }
}

extension StorageLocation {
    static let roomy = StorageLocation(volume: "disk9s1", container: "disk9", containerFreeBytes: 4_000 * .gib, volumeAvailableBytes: 4_000 * .gib)
}

extension RunningGuest {
    static func external(_ name: String, _ spec: GuestSpec) -> RunningGuest {
        RunningGuest(vmDirectory: "/Volumes/QA/tart/vms/\(name)", spec: spec)
    }

    static func managed(_ name: String, _ spec: GuestSpec) -> RunningGuest {
        RunningGuest(vmDirectory: HostSnapshot.managedVMs + "/" + name, spec: spec)
    }
}

extension HostSnapshot {
    static let managedVMs = "/Users/runner/.tart/vms"

    static func dedicated(
        guests: [RunningGuest] = [],
        storage: [StorageRole: StorageLocation] = [.virtualMachines: .roomy, .cache: .roomy, .startup: .roomy]
    ) -> HostSnapshot {
        HostSnapshot(
            physicalCPUCount: 18,
            physicalMemoryBytes: 36 * .gib,
            memoryPressure: .normal,
            guests: .known(guests),
            storage: storage,
            managedVirtualMachinesDirectory: managedVMs,
            template: .linux
        )
    }
}

extension CapacityDecision {
    var shortfalls: [CapacityShortfall] {
        guard case let .hold(reasons) = self else {
            return []
        }
        return reasons.compactMap { if case let .shortfall(shortfall) = $0 { shortfall } else { nil } }
    }
}
