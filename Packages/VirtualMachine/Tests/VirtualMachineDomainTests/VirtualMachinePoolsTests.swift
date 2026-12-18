@testable import VirtualMachineDomain
import XCTest

@MainActor
final class VirtualMachinePoolsTests: XCTestCase {
    func testBothPoolsRunAtOnceAndRecycleIndependently() async throws {
        let setup = await PoolsSetup()
        XCTAssertTrue(setup.pools.start(.macOS, numberOfMachines: 1))
        XCTAssertTrue(setup.pools.start(.linux, numberOfMachines: 2))
        try await waitUntil { setup.host.running == ["mac-1", "linux-1", "linux-2"] }

        setup.host.finish("linux-1")
        try await waitUntil { setup.host.clones("linux-1") == 2 && setup.host.running.count == 3 }
        setup.host.finish("mac-1")
        try await waitUntil { setup.host.clones("mac-1") == 2 && setup.host.running.count == 3 }

        XCTAssertEqual(setup.host.clones("linux-2"), 1)
        let reserved = await setup.admission.reservedSlots
        XCTAssertEqual(reserved, ["linux-1", "linux-2", "mac-1"])
        setup.stopAll()
    }

    func testDrainingOnePoolLetsItsJobsFinishWhileTheOtherKeepsRecycling() async throws {
        let setup = await PoolsSetup()
        setup.pools.start(.macOS, numberOfMachines: 1)
        setup.pools.start(.linux, numberOfMachines: 1)
        try await waitUntil { setup.host.running == ["mac-1", "linux-1"] }

        setup.pools.stop(.linux)
        XCTAssertTrue(setup.pools.fleet(.linux).isStopping)
        try await Task.sleep(for: .milliseconds(20))
        XCTAssertEqual(setup.host.running, ["mac-1", "linux-1"], "Draining must not force a listening runner off")

        setup.host.finish("linux-1")
        try await waitUntil { !setup.pools.fleet(.linux).isStarted }
        setup.host.finish("mac-1")
        try await waitUntil { setup.host.clones("mac-1") == 2 && setup.host.running == ["mac-1"] }

        XCTAssertEqual(setup.host.clones("linux-1"), 1)
        XCTAssertTrue(setup.pools.fleet(.macOS).isStarted)
        XCTAssertFalse(setup.pools.fleet(.macOS).isStopping)
        setup.stopAll()
    }

    /// An unreferenced VM already named like a slot makes Tart refuse the clone (it never overwrites without
    /// `--overwrite`). A pool deletes only guests it cloned itself, so retries, a stop and a drain leave that VM alone.
    func testAnExistingVMNamedLikeASlotIsNeverDeleted() async throws {
        let setup = await PoolsSetup()
        setup.host.failingClonePrefix = "linux-2"
        setup.pools.start(.linux, numberOfMachines: 2)
        try await waitUntil { setup.host.running == ["linux-1"] }
        try await waitUntil { setup.host.events.filter { $0 == "clone failed linux-2" }.count >= 3 }
        setup.host.finish("linux-1")
        try await waitUntil { setup.host.events.contains("delete linux-1") }
        setup.pools.stop(.linux)
        for _ in 0 ..< 1_000 where setup.pools.fleet(.linux).isStarted {
            setup.host.finish("linux-1")
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertFalse(setup.pools.fleet(.linux).isStarted, "the drain ends")
        XCTAssertFalse(setup.host.events.contains("delete linux-2"), "\(setup.host.events)")
        XCTAssertFalse(setup.host.events.contains("clone linux-2"))
        try await waitUntil { await setup.admission.reservedSlots.isEmpty }
    }

    func testBrokenPoolNeitherStopsNorHoldsCapacityFromTheHealthyPool() async throws {
        let setup = await PoolsSetup()
        setup.host.failingClonePrefix = "linux"
        setup.pools.start(.linux, numberOfMachines: 2)
        setup.pools.start(.macOS, numberOfMachines: 1)
        try await waitUntil { setup.host.running == ["mac-1"] }
        try await waitUntil { setup.host.events.filter { $0.hasPrefix("clone failed linux") }.count >= 6 }

        setup.host.finish("mac-1")
        try await waitUntil { setup.host.clones("mac-1") == 2 && setup.host.running == ["mac-1"] }

        XCTAssertTrue(setup.pools.fleet(.macOS).isStarted)
        XCTAssertTrue(setup.pools.fleet(.linux).isStarted)
        setup.pools.fleet(.linux).stopImmediately()
        try await waitUntil { !setup.pools.fleet(.linux).isStarted }
        try await waitUntil { await setup.admission.reservedSlots == ["mac-1"] }
        XCTAssertEqual(setup.host.running, ["mac-1"])
        setup.stopAll()
    }

    func testOneHostBudgetCoversBothPoolsAtTheBoundary() async throws {
        // 18 cores and 36 GiB less a 4-core, 12-GiB reserve fit two Macs (3 cores, 4 GiB) and four Linux guests (2 cores, 4 GiB).
        let setup = await PoolsSetup()
        setup.pools.start(.macOS, numberOfMachines: 2)
        setup.pools.start(.linux, numberOfMachines: 5)
        try await waitUntil { setup.host.running.count == 6 && setup.pools.fleet(.linux).heldStarts.count == 1 }
        try await Task.sleep(for: .milliseconds(30))

        XCTAssertEqual(setup.host.running.filter { $0.hasPrefix("mac") }.count, 2)
        XCTAssertEqual(setup.host.running.filter { $0.hasPrefix("linux") }.count, 4)
        let held = try XCTUnwrap(setup.pools.fleet(.linux).heldStarts.values.first)
        XCTAssertTrue(held.contains { if case .shortfall = $0 { true } else { false } }, "\(held)")
        let reserved = await setup.admission.reservedSlots
        XCTAssertEqual(reserved.count, 6, "A held start must not hold a reservation")

        let finished = try XCTUnwrap(setup.host.running.first { $0.hasPrefix("linux") })
        setup.host.finish(finished)
        try await waitUntil { setup.host.running.count == 6 && setup.host.clones(finished) + setup.host.events.filter { $0 == "clone linux-5" }.count >= 2 }
        XCTAssertLessThanOrEqual(setup.host.running.count, 6)
        setup.stopAll()
    }

    func testConcurrentReplacementsInBothPoolsStayWithinOneHostBudget() async throws {
        let setup = await PoolsSetup()
        setup.pools.start(.macOS, numberOfMachines: 2)
        // The host fits two Macs and four Linux guests, so the fifth Linux start waits for capacity.
        setup.pools.start(.linux, numberOfMachines: 5)
        try await waitUntil { setup.host.running.count == 6 && setup.pools.fleet(.linux).heldStarts.count == 1 }
        let original = await setup.admission.reservedSlots
        let peaks = Peaks()
        let sampler = Task.detached { [host = setup.host, admission = setup.admission] in
            while !Task.isCancelled {
                peaks.record(running: host.running, reserved: await admission.reservedSlots.count)
                try? await Task.sleep(for: .milliseconds(1))
            }
        }

        setup.host.hold("delete")
        setup.host.hold("clone")
        for name in ["mac-1", "mac-2", "linux-1", "linux-3"] {
            setup.host.finish(name)
        }
        try await waitUntil { setup.host.running == ["linux-2", "linux-4"] }
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(setup.host.events.filter { $0.hasPrefix("clone") }.count, 6, "No replacement may start before its predecessor is deleted")
        let whileDeleting = await setup.admission.reservedSlots
        XCTAssertEqual(whileDeleting, original, "A guest still being deleted keeps its capacity from the other pool")

        setup.host.resume("delete")
        try await waitUntil { setup.host.events.filter { $0.hasPrefix("delete") }.count == 4 }
        try await waitUntil { await setup.admission.reservedSlots.count == 6 }
        setup.host.resume("clone")
        // Which start wins the freed capacity is a race; the budget is not.
        try await waitUntil { setup.host.running.count == 6 && setup.host.events.filter { $0.hasPrefix("clone") }.count == 10 }
        try await Task.sleep(for: .milliseconds(30))
        sampler.cancel()

        XCTAssertEqual(setup.host.running.count, 6)
        XCTAssertEqual(setup.host.clones("linux-2") + setup.host.clones("linux-4"), 2, "Running jobs are never replaced")
        XCTAssertLessThanOrEqual(peaks.running, 6)
        XCTAssertLessThanOrEqual(peaks.macOS, 2)
        XCTAssertLessThanOrEqual(peaks.reserved, 6)
        setup.stopAll()
    }

    func testExternalMacsBlockTheMacPoolButNotLinux() async throws {
        let snapshot = HostSnapshot.dedicated(guests: [.external("qa-1", .mac), .external("qa-2", .mac)])
        let setup = await PoolsSetup(snapshot: snapshot)
        setup.pools.start(.macOS, numberOfMachines: 1)
        setup.pools.start(.linux, numberOfMachines: 1)
        try await waitUntil { setup.host.running == ["linux-1"] && !setup.pools.fleet(.macOS).heldStarts.isEmpty }

        let held = try XCTUnwrap(setup.pools.fleet(.macOS).heldStarts["mac-1"])
        XCTAssertTrue(held.contains { if case let .shortfall(shortfall) = $0 { shortfall.resource == .macOSGuests } else { false } }, "\(held)")
        XCTAssertEqual(setup.host.clones("mac-1"), 0)
        setup.stopAll()
    }

    func testZeroCountsLeaveBothPoolsStopped() async throws {
        let setup = await PoolsSetup()
        XCTAssertFalse(setup.pools.start(.macOS, numberOfMachines: 0))
        XCTAssertFalse(setup.pools.start(.linux, numberOfMachines: 0))
        try await Task.sleep(for: .milliseconds(20))

        XCTAssertFalse(setup.pools.isAnyStarted)
        XCTAssertEqual(setup.host.events, [])
        XCTAssertEqual(setup.pools.startRefusals, [:])
    }

    func testPoolsThatShareATemplateAreBothRefused() async throws {
        let setup = await PoolsSetup(macTemplate: "shared", linuxTemplate: "shared")

        XCTAssertFalse(setup.pools.start(.macOS, numberOfMachines: 1))
        XCTAssertFalse(setup.pools.start(.linux, numberOfMachines: 1))
        try await Task.sleep(for: .milliseconds(20))

        XCTAssertNotNil(setup.pools.startRefusals[.macOS])
        XCTAssertNotNil(setup.pools.startRefusals[.linux])
        XCTAssertFalse(setup.pools.isAnyStarted)
        XCTAssertEqual(setup.host.events, [], "Nothing may be cloned or deleted")
    }

    func testCloneThatWouldTakeTheOtherPoolsTemplateNameIsRefused() async throws {
        let setup = await PoolsSetup(macTemplate: "runner", linuxTemplate: "runner-1")

        XCTAssertFalse(setup.pools.start(.macOS, numberOfMachines: 1))
        XCTAssertTrue(setup.pools.start(.linux, numberOfMachines: 1))
        try await waitUntil { setup.host.running == ["runner-1-1"] }

        XCTAssertNotNil(setup.pools.startRefusals[.macOS])
        XCTAssertFalse(setup.host.events.contains("clone runner-1"))
        XCTAssertFalse(setup.host.events.contains { $0.hasPrefix("delete") })
        setup.stopAll()
    }

    func testAPoolNeverClonesOverAManualVMEvenWhenItsTemplateIsChosenLater() async throws {
        let setup = await PoolsSetup(macTemplate: "base", protectedNames: ["base-1", "manual-vm-2"])

        XCTAssertFalse(setup.pools.start(.macOS, numberOfMachines: 1))
        XCTAssertTrue(setup.pools.start(.linux, numberOfMachines: 1), "unrelated numbered names stay allowed")
        try await waitUntil { setup.host.running == ["linux-1"] }

        XCTAssertNotNil(setup.pools.startRefusals[.macOS])
        XCTAssertFalse(setup.host.events.contains { $0.contains("base-1") }, "the manual disk is neither cloned over nor deleted")
        setup.stopAll()
    }

    func testPoolsWithTheSameCustomRunnerNameAreRefused() async throws {
        let setup = await PoolsSetup(runnerNames: [.macOS: "CI Runner", .linux: "ci runner "])

        XCTAssertFalse(setup.pools.start(.linux, numberOfMachines: 1))

        XCTAssertNotNil(setup.pools.startRefusals[.linux])
        XCTAssertEqual(setup.host.events, [])
    }

    func testCountAboveThePoolLimitIsRefusedWithAReason() async throws {
        let setup = await PoolsSetup()

        XCTAssertFalse(setup.pools.start(.macOS, numberOfMachines: 3))

        XCTAssertNotNil(setup.pools.startRefusals[.macOS])
        XCTAssertEqual(setup.host.events, [])
    }
}

@MainActor
private struct PoolsSetup {
    let host = FakeHost()
    let admission: HostCapacityAdmission
    let pools: VirtualMachinePools

    init(
        snapshot: HostSnapshot = .dedicated(),
        macTemplate: String = "mac",
        linuxTemplate: String = "linux",
        runnerNames: [RunnerPool: String] = [:],
        protectedNames: Set<String> = []
    ) async {
        let provider = FakeSnapshotProvider(snapshot)
        await provider.setTemplates(Dictionary([(macTemplate, .mac), (linuxTemplate, .linux)]) { first, _ in first })
        admission = HostCapacityAdmission(
            snapshotProvider: provider,
            logger: SilentLogger(),
            sleep: { _ in try await Task.sleep(for: .milliseconds(2)) }
        )
        let fastRetry: (Duration) async throws -> Void = { _ in try await Task.sleep(for: .milliseconds(2)) }
        pools = VirtualMachinePools(
            macOS: VirtualMachineFleet(
                logger: SilentLogger(),
                admission: admission,
                baseVirtualMachine: FakeVirtualMachine(name: macTemplate, host: host),
                maximumNumberOfMachines: 2,
                sleep: fastRetry
            ),
            linux: VirtualMachineFleet(
                logger: SilentLogger(),
                admission: admission,
                baseVirtualMachine: FakeVirtualMachine(name: linuxTemplate, host: host),
                maximumNumberOfMachines: 8,
                sleep: fastRetry
            ),
            customRunnerName: { runnerNames[$0] ?? "" },
            protectedNames: { protectedNames }
        )
    }

    func stopAll() {
        for pool in RunnerPool.allCases {
            pools.fleet(pool).stopImmediately()
        }
    }
}

private final class Peaks: @unchecked Sendable {
    private let lock = NSLock()
    private var values = (running: 0, macOS: 0, reserved: 0)

    var running: Int { lock.withLock { values.running } }
    var macOS: Int { lock.withLock { values.macOS } }
    var reserved: Int { lock.withLock { values.reserved } }

    func record(running names: Set<String>, reserved: Int) {
        lock.withLock {
            values.running = max(values.running, names.count)
            values.macOS = max(values.macOS, names.filter { $0.hasPrefix("mac") }.count)
            values.reserved = max(values.reserved, reserved)
        }
    }
}

extension FakeHost {
    func clones(_ name: String) -> Int {
        events.filter { $0 == "clone \(name)" }.count
    }
}
