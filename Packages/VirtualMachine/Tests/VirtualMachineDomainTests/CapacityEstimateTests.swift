@testable import VirtualMachineDomain
import XCTest

final class CapacityEstimateTests: XCTestCase {
    // Example 1: 18 cores and 36 GiB, reserve 4 cores and 12 GiB, ample disk.
    func testTwoMacAndFourLinuxConsumeFourteenCoresAndTwentyFourGiB() {
        let estimate = CapacityEstimate.example(counts: (2, 4))
        XCTAssertEqual(estimate.decision, .admit)
        let cpu = estimate.usage(.cpu)
        XCTAssertEqual([cpu?.reserved, cpu?.guests, cpu?.available], [4, 14, 18])
        XCTAssertEqual(cpu?.remaining, 0)
        let memory = estimate.usage(.memory)
        XCTAssertEqual([memory?.reserved, memory?.guests, memory?.available], [12 * .gib, 24 * .gib, 36 * .gib])
        XCTAssertEqual(estimate.linuxFit(macOSCount: 2), .fits(4, limit: .shortfall(CapacityShortfall(resource: .cpu, required: 20, available: 18))))
    }

    // Example 2: the same host with two external Macs at 4 cores and 8 GiB each.
    func testTwoExternalMacsLeaveNoMacSlotAndRoomForTwoLinux() {
        let estimate = CapacityEstimate.example(counts: (2, 4), guests: [.external("qa-1", .qaMac), .external("qa-2", .qaMac)])
        XCTAssertEqual(estimate.linuxFit(macOSCount: 2), .macOSDoesNotFit([
            CapacityShortfall(resource: .macOSGuests, required: 4, available: 2)
        ]))
        XCTAssertEqual(estimate.linuxFit(macOSCount: 1), .macOSDoesNotFit([
            CapacityShortfall(resource: .macOSGuests, required: 3, available: 2)
        ]))
        XCTAssertEqual(estimate.linuxFit(macOSCount: 0), .fits(2, limit: .shortfall(
            CapacityShortfall(resource: .memory, required: 40 * .gib, available: 36 * .gib)
        )))
        let cpu = estimate.usage(.cpu)
        XCTAssertEqual([cpu?.external, cpu?.managed], [8, 14], "existing guests are kept apart from new managed capacity")
        XCTAssertEqual(estimate.firstExhausted?.resource, .cpu)
    }

    // Example 3: growth 24 and 12 GiB per guest, cache 16 GiB and 20 GiB held free.
    func testVirtualMachineDriveNeedsOneHundredThirtyTwoGiBIncludingTwentyHeldFree() {
        let estimate = CapacityEstimate.example(counts: (2, 4), storage: .separateDrives)
        let storage = estimate.storage
        XCTAssertEqual(storage.growth[.macOS], 48 * .gib)
        XCTAssertEqual(storage.growth[.linux], 48 * .gib)
        XCTAssertEqual(storage.guestCounts, [.macOS: 2, .linux: 4])
        XCTAssertEqual(storage.perGuestBytes, [.macOS: 24 * .gib, .linux: 12 * .gib])
        XCTAssertEqual(storage.cacheGrowthBytes, 16 * .gib)
        XCTAssertEqual(storage.heldFreeBytes, 20 * .gib)
        XCTAssertEqual(storage.virtualMachineDemandBytes, 132 * .gib)
        XCTAssertEqual(storage.scopes.first { $0.resource == .storage(device: "disk5", roles: [.virtualMachines, .cache]) }?.needed, 132 * .gib)
    }

    // Example 4: 20 GiB startup reserve plus 8 GiB of swap growth.
    func testStartupNeedsTwentyEightGiBSeparatelyAndOneHundredSixtyWhenShared() {
        let separate = CapacityEstimate.example(counts: (2, 4), storage: .separateDrives).storage
        XCTAssertEqual(separate.startupDemandBytes, 28 * .gib)
        XCTAssertFalse(separate.isShared)
        XCTAssertEqual(separate.scopes.first { $0.resource == .storage(device: "disk3", roles: [.startup]) }?.needed, 28 * .gib)
        let shared = CapacityEstimate.example(counts: (2, 4), storage: .shared(free: 400)).storage
        XCTAssertTrue(shared.isShared)
        XCTAssertEqual(shared.scopes.map(\.needed), [160 * .gib])
    }

    // Example 5: shared storage with 130 GiB free.
    func testSharedShortfallOffersTwoMacAndOneLinux() {
        let estimate = CapacityEstimate.example(counts: (2, 4), storage: .shared(free: 130))
        XCTAssertEqual(estimate.firstExhausted?.deficit, 30 * .gib)
        let shortfall = CapacityShortfall(resource: .storage(device: "disk3", roles: [.virtualMachines, .cache, .startup]), required: 136 * .gib, available: 130 * .gib)
        XCTAssertEqual(estimate.linuxFit(macOSCount: 2), .fits(1, limit: .shortfall(shortfall)))
        XCTAssertEqual(estimate.usage(macOSCount: 2, linuxCount: 1).first { $0.resource == shortfall.resource }?.needed, 124 * .gib)
        let offer = estimate.with(counts: (2, 1))
        XCTAssertEqual(offer.decision, .admit)
        XCTAssertEqual(offer.storage.scopes.map(\.needed), [124 * .gib])
    }

    func testEveryExampleAgreesWithSequentialAdmission() {
        let examples: [CapacityEstimate] = [
            .example(counts: (2, 4)),
            .example(counts: (2, 4), guests: [.external("qa-1", .qaMac), .external("qa-2", .qaMac)]),
            .example(counts: (2, 4), storage: .separateDrives),
            .example(counts: (2, 4), storage: .shared(free: 130)),
            .example(counts: (0, 2), guests: [.external("qa-1", .qaMac), .external("qa-2", .qaMac)], storage: .shared(free: 62))
        ]
        for (index, estimate) in examples.enumerated() {
            for macOSCount in 0 ... 2 {
                let admitted = admitSequentially(estimate, macOSCount: macOSCount)
                switch estimate.linuxFit(macOSCount: macOSCount) {
                case let .fits(linux, _):
                    XCTAssertEqual(admitted.macOS, macOSCount, "example \(index), \(macOSCount) macOS")
                    XCTAssertEqual(admitted.linux, linux, "example \(index), \(macOSCount) macOS")
                case .macOSDoesNotFit:
                    XCTAssertLessThan(admitted.macOS, macOSCount, "example \(index), \(macOSCount) macOS")
                default:
                    XCTFail("example \(index) should be measurable")
                }
            }
        }
    }

    func testOutstandingReservationsAreChargedOnce() {
        let committed = [ManagedGuest(name: "fleet-1", spec: .linux)]
        let estimate = CapacityEstimate.example(counts: (0, 2), guests: [.managed("fleet-1", .linux)], committed: committed)
        let cpu = estimate.usage(.cpu)
        XCTAssertEqual([cpu?.external, cpu?.committed, cpu?.proposed], [0, 2, 2])
        XCTAssertEqual(estimate.with(counts: (0, 1)).usage(.cpu)?.proposed, 0, "the running guest already is one of the configured Linux guests")
    }

    func testAlreadyWrittenBytesAreNotChargedAgain() {
        let committed = [ManagedGuest(name: "fleet-1", spec: .mac, writtenBytes: 20 * .gib)]
        let estimate = CapacityEstimate.example(counts: (1, 0), guests: [.managed("fleet-1", .mac)], committed: committed, storage: .separateDrives)
        XCTAssertEqual(estimate.storage.growth[.macOS], 4 * .gib)
        XCTAssertEqual(estimate.storage.unmeasuredRunningGuests, 0)
        let fresh = CapacityEstimate.example(counts: (1, 0), guests: [.managed("fleet-1", .mac)], committed: [ManagedGuest(name: "fleet-1", spec: .mac)])
        XCTAssertEqual(fresh.storage.unmeasuredRunningGuests, 1)
    }

    func testEstimateChargesARunningCloneWhatTheSnapshotMeasuredOnce() {
        // Production reservations carry no written bytes; only the snapshot measures a running clone.
        var running = RunningGuest.managed("fleet-1", .mac)
        running.writtenBytes = 20 * .gib
        let committed = [ManagedGuest(name: "fleet-1", spec: .mac)]
        let estimate = CapacityEstimate.example(counts: (2, 0), guests: [running], committed: committed, storage: .separateDrives)
        XCTAssertEqual(estimate.storage.growth[.macOS], 28 * .gib, "4 GiB left on the running clone plus 24 GiB for the new Mac")
        XCTAssertEqual(estimate.storage.unmeasuredRunningGuests, 0)
        let admission = estimate.reading.policy.usage(estimate.reading.snapshot, committed: committed, proposed: [.mac])
        XCTAssertEqual(estimate.storage.scopes, admission.filter { if case .storage = $0.resource { true } else { false } })

        var overgrown = running
        overgrown.writtenBytes = 30 * .gib
        let wrong = CapacityEstimate.example(counts: (1, 0), guests: [overgrown], committed: committed, storage: .separateDrives)
        XCTAssertEqual(wrong.storage.growth[.macOS], 24 * .gib, "more than the budget keeps the full budget charged")
    }

    func testAQEMUGuestSpendsCPUAndMemoryButNoMacSlot() {
        let qemu = RunningGuest(vmDirectory: "qemu:4242", spec: GuestSpec(os: .other, cpuCount: 6, memoryBytes: 8 * .gib))
        let estimate = CapacityEstimate.example(counts: (2, 4), guests: [qemu])
        XCTAssertEqual(estimate.usage(.cpu)?.external, 6)
        XCTAssertEqual(estimate.usage(.memory)?.external, 8 * .gib)
        XCTAssertEqual(estimate.usage(.macOSGuests)?.external, 0)
        XCTAssertEqual(estimate.decision, estimate.reading.policy.evaluate(
            estimate.reading.snapshot, committed: [], proposed: [.mac, .mac, .linux, .linux, .linux, .linux]
        ))
        XCTAssertNotEqual(estimate.decision, .admit, "the mix needs 14 cores and the QEMU guest 6, but only 14 are left after the reserve")
    }

    func testMissingMeasurementsExplainInsteadOfGuessing() {
        var estimate = CapacityEstimate.example(counts: (1, 1))
        estimate.reading.snapshot.storage[.startup] = nil
        XCTAssertEqual(estimate.linuxFit(macOSCount: 1), .unknown(.missingVolume(.startup)))
        XCTAssertEqual(estimate.conditions, [.missingVolume(.startup)])
        estimate.reading.snapshot.guests = .unknown("1 virtual machine is running outside Tart")
        XCTAssertEqual(estimate.linuxFit(macOSCount: 1), .unknown(.inventoryUnknown("1 virtual machine is running outside Tart")))
        var noTemplate = CapacityEstimate.example(counts: (1, 1))
        noTemplate.reading.templates[.linux] = nil
        XCTAssertEqual(noTemplate.linuxFit(macOSCount: 1), .templateMissing(.linux))
        XCTAssertNil(noTemplate.decision)
    }

    func testMemoryPressureHoldsStartsButDoesNotChangeTheFit() {
        var estimate = CapacityEstimate.example(counts: (2, 4))
        estimate.reading.snapshot.memoryPressure = .warning
        XCTAssertEqual(estimate.conditions, [.memoryPressure(.warning)])
        XCTAssertEqual(estimate.decision, .hold([.memoryPressure(.warning)]))
        XCTAssertEqual(estimate.linuxFit(macOSCount: 2), CapacityEstimate.example(counts: (2, 4)).linuxFit(macOSCount: 2))
    }

    func testLinuxPoolMaximumLimitsTheSuggestion() {
        let estimate = CapacityEstimate.example(counts: (0, 1), maximumLinux: 3)
        XCTAssertEqual(estimate.linuxFit(macOSCount: 0), .fits(3, limit: .poolMaximum(3)))
    }

    func testMemoryAndSwapKeepOvercommitScenariosIllustrative() {
        var estimate = CapacityEstimate.example(counts: (2, 4), storage: .separateDrives)
        estimate.reading.snapshot.swapUsedBytes = 10 * .gib
        let memory = estimate.memory
        XCTAssertEqual(memory.swapUsedBytes, 10 * .gib)
        XCTAssertEqual(memory.swapGrowthAllowanceBytes, 8 * .gib)
        XCTAssertEqual(memory.startupFreeBytes, 62 * .gib)
        XCTAssertEqual(memory.conservativeBudgetBytes, 24 * .gib)
        XCTAssertEqual(memory.scenarios.map(\.percent), [0, 15, 30])
        XCTAssertEqual(memory.scenarios.map(\.isTested), [true, false, false])
        XCTAssertEqual(memory.scenarios.map(\.startupAllowanceBytes), [28 * .gib, 34 * .gib, 39 * .gib])
        XCTAssertEqual(memory.scenarios.map { Double($0.virtualMachineBudgetBytes) / Double(UInt64.gib) }, [24, 29.4, 34.8], accuracy: 0.01)
        XCTAssertEqual(estimate.linuxFit(macOSCount: 2), .fits(4, limit: .shortfall(CapacityShortfall(resource: .cpu, required: 20, available: 18))))
    }

    func testReadingDoesNotReserveAnything() async throws {
        let provider = FakeSnapshotProvider(.dedicated())
        await provider.setTemplates(["mac-template": .mac, "linux-template": .linux])
        let admission = HostCapacityAdmission(snapshotProvider: provider, logger: SilentLogger(), sleep: { _ in })
        try await admission.admit(slot: "fleet-1", template: "linux-template") { _ in }
        let reading = try await admission.read(templates: [.macOS: "mac-template", .linux: "linux-template"])
        XCTAssertEqual(reading.templates, [.macOS: .mac, .linux: .linux])
        XCTAssertEqual(reading.committed, [ManagedGuest(name: "fleet-1", spec: .linux)])
        XCTAssertEqual(reading.policy, CapacityPolicy())
        let reserved = await admission.reservedSlots
        XCTAssertEqual(reserved, ["fleet-1"])
    }

    func testReadingSkipsUnreadableTemplates() async throws {
        let provider = FakeSnapshotProvider(.dedicated())
        await provider.setTemplates(["linux-template": .linux])
        await provider.setUnreadable(["missing"])
        let admission = HostCapacityAdmission(snapshotProvider: provider, logger: SilentLogger(), sleep: { _ in })
        let reading = try await admission.read(templates: [.macOS: "missing", .linux: "linux-template"])
        XCTAssertEqual(reading.templates, [.linux: .linux])
    }

    // A template read that never finished is a reason to show, not a template that does not exist.
    func testReadingReportsATemplateReadThatTimedOut() async throws {
        let provider = FakeSnapshotProvider(.dedicated())
        await provider.setTemplates(["linux-template": .linux])
        await provider.setTimedOut(["mac-template"])
        let admission = HostCapacityAdmission(snapshotProvider: provider, logger: SilentLogger(), sleep: { _ in })
        do {
            _ = try await admission.read(templates: [.macOS: "mac-template", .linux: "linux-template"])
            XCTFail("A timed-out template read must not read as a missing template")
        } catch let error as HostReadTimedOut {
            XCTAssertEqual(error.step, "tart get mac-template")
            XCTAssertTrue(error.localizedDescription.contains("removable volume"), error.localizedDescription)
        }
    }

    func testReadingWithoutAnyTemplateReturnsTheHostInsteadOfThrowing() async throws {
        let provider = FakeSnapshotProvider(.dedicated(guests: [.external("qa-1", .qaMac)]))
        await provider.setUnreadable(["missing"])
        let admission = HostCapacityAdmission(snapshotProvider: provider, logger: SilentLogger(), sleep: { _ in })
        let reading = try await admission.read(templates: [.macOS: "missing", .linux: "missing"])
        XCTAssertEqual(reading.templates, [:])
        // The host comes from the provider's template-less read, which no start uses.
        XCTAssertEqual(reading.snapshot, .dedicated(guests: [.external("qa-1", .qaMac)]))
        let hostReads = await provider.hostReads
        XCTAssertEqual(hostReads, 1)
        XCTAssertEqual(reading.committed, [])
        let counts = [RunnerPool.macOS: 1, .linux: 2]
        let estimate = CapacityEstimate(reading: reading, counts: counts, maximumCounts: [.macOS: 2, .linux: 18])
        XCTAssertNil(estimate.decision, "a guest count is never guessed without a template")
        let cpu = estimate.usage(.cpu)
        XCTAssertEqual([cpu?.external, cpu?.managed, cpu?.available], [4, 0, 18])
        let memory = estimate.usage(.memory)
        XCTAssertEqual([memory?.external, memory?.available], [8 * .gib, 36 * .gib])
        XCTAssertEqual(estimate.linuxFit(macOSCount: 1), .templateMissing(.macOS))
    }
}

private extension CapacityEstimateTests {
    /// Admits one guest at a time, as the fleets do, and counts how many of each start before the first hold.
    func admitSequentially(_ estimate: CapacityEstimate, macOSCount: Int) -> (macOS: Int, linux: Int) {
        let policy = estimate.reading.policy
        var snapshot = estimate.reading.snapshot
        snapshot.memoryPressure = .normal
        var committed = estimate.reading.committed
        var admitted = (macOS: 0, linux: 0)
        for index in 0 ..< macOSCount {
            guard policy.evaluate(snapshot, committed: committed, proposed: [.mac]) == .admit else {
                return admitted
            }
            committed.append(ManagedGuest(name: "mac-\(index)", spec: .mac))
            admitted.macOS += 1
        }
        let maximum = estimate.maximumCounts[.linux] ?? 0
        while admitted.linux < maximum, policy.evaluate(snapshot, committed: committed, proposed: [.linux]) == .admit {
            committed.append(ManagedGuest(name: "linux-\(admitted.linux)", spec: .linux))
            admitted.linux += 1
        }
        return admitted
    }
}

enum ExampleStorage {
    case ample
    case separateDrives
    case shared(free: UInt64)

    var locations: [StorageRole: StorageLocation] {
        switch self {
        case .ample:
            return [.virtualMachines: .roomy, .cache: .roomy, .startup: .roomy]
        case .separateDrives:
            let vms = StorageLocation(volume: "disk5s1", container: "disk5", containerFreeBytes: 3_289 * .gib, volumeAvailableBytes: 3_289 * .gib)
            let startup = StorageLocation(volume: "disk3s6", container: "disk3", containerFreeBytes: 62 * .gib, volumeAvailableBytes: 62 * .gib)
            return [.virtualMachines: vms, .cache: vms, .startup: startup]
        case let .shared(free):
            let vms = StorageLocation(volume: "disk3s5", container: "disk3", containerFreeBytes: free * .gib, volumeAvailableBytes: free * .gib)
            let startup = StorageLocation(volume: "disk3s6", container: "disk3", containerFreeBytes: free * .gib, volumeAvailableBytes: free * .gib)
            return [.virtualMachines: vms, .cache: vms, .startup: startup]
        }
    }
}

extension CapacityEstimate {
    static func example(
        counts: (macOS: Int, linux: Int),
        guests: [RunningGuest] = [],
        committed: [ManagedGuest] = [],
        storage: ExampleStorage = .ample,
        maximumLinux: Int = 18
    ) -> CapacityEstimate {
        CapacityEstimate(
            reading: HostCapacityReading(
                policy: CapacityPolicy(),
                snapshot: .dedicated(guests: guests, storage: storage.locations),
                templates: [.macOS: .mac, .linux: .linux],
                committed: committed
            ),
            counts: [.macOS: counts.macOS, .linux: counts.linux],
            maximumCounts: [.macOS: 2, .linux: maximumLinux]
        )
    }

    func with(counts: (macOS: Int, linux: Int)) -> CapacityEstimate {
        CapacityEstimate(reading: reading, counts: [.macOS: counts.macOS, .linux: counts.linux], maximumCounts: maximumCounts)
    }

    func usage(_ resource: CapacityResource) -> ResourceUsage? {
        usage.first { $0.resource == resource }
    }
}

private func XCTAssertEqual(_ lhs: [Double], _ rhs: [Double], accuracy: Double, file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertEqual(lhs.count, rhs.count, file: file, line: line)
    for (left, right) in zip(lhs, rhs) {
        XCTAssertEqual(left, right, accuracy: accuracy, file: file, line: line)
    }
}
