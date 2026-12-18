@testable import HistoryDomain
import VirtualMachineDomain
import XCTest

final class AllocationCapacityTests: XCTestCase {
    private let gib = UInt64(1) << 30

    func testIllustratedMoveNeedsOneMoreCoreAndTwelveGiBOfVMStorage() {
        let capacity = SyntheticHistory.capacity()

        let current = capacity.fit(RunnerMix(macOS: 1, linux: 5))
        let proposed = capacity.fit(RunnerMix(macOS: 2, linux: 4))

        XCTAssertEqual(
            current.requirements,
            MixRequirements(cpuCores: 13, memoryBytes: 24 * gib, virtualMachineStorageBytes: 120 * gib, startupStorageBytes: 28 * gib)
        )
        XCTAssertEqual(
            proposed.requirements,
            MixRequirements(cpuCores: 14, memoryBytes: 24 * gib, virtualMachineStorageBytes: 132 * gib, startupStorageBytes: 28 * gib)
        )
        XCTAssertTrue(current.fits)
        XCTAssertTrue(proposed.fits)
    }

    func testAMixFitsOnlyWhenAdmissionWouldAdmitIt() {
        let capacity = SyntheticHistory.capacity()
        let tooMany = capacity.fit(RunnerMix(macOS: 2, linux: 5))
        XCTAssertFalse(tooMany.fits)
        XCTAssertEqual(tooMany.shortfalls, ["Not enough: CPU needs 20 cores, host has 18", "Not enough: memory needs 40 GiB, host has 36 GiB"])
        let short = SyntheticHistory.capacity(vmFreeBytes: 130 * gib).fit(RunnerMix(macOS: 2, linux: 4))
        XCTAssertFalse(short.fits, "132 GiB of VM storage on 130 GiB free")
        let unknown = SyntheticHistory.capacity(guests: .unknown("tart list failed")).fit(RunnerMix(macOS: 2, linux: 4))
        XCTAssertEqual(unknown.conditions, ["Running guests are unknown: tart list failed"])
        XCTAssertFalse(unknown.fits)
    }

    func testRunningManagedGuestsAreChargedOnce() {
        let committed = (1 ... 5).map { ManagedGuest(name: "linux-\($0)", spec: SyntheticHistory.linuxTemplate) }
            + [ManagedGuest(name: "mac-1", spec: SyntheticHistory.macTemplate)]
        let guests = committed.map { RunningGuest(vmDirectory: "/vms/" + $0.name, spec: $0.spec) }
        let running = SyntheticHistory.capacity(guests: .known(guests), committed: committed)

        let fit = running.fit(RunnerMix(macOS: 2, linux: 4))

        XCTAssertEqual(fit.requirements?.cpuCores, 16, "five running Linux guests stay until they finish; one new macOS guest")
        XCTAssertFalse(fit.fits)
        XCTAssertTrue(running.fit(RunnerMix(macOS: 1, linux: 5)).fits)
    }
}
