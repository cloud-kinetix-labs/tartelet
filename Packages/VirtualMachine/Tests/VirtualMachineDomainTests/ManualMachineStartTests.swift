@testable import VirtualMachineDomain
import VirtualMachineTestSupport
import XCTest

private let selected = ManualLibrary.selected
private let qa = ManualLibrary.qa

@MainActor
final class ManualMachineStartTests: XCTestCase {
    func testStartChecksCapacityFreshAndLaunchesNothingWhenHeld() async throws {
        let host = FakeManualHost()
        host.libraries[selected] = ["dev-box": .stopped]
        let admission = FakeManualAdmission()
        admission.refusal = [.memoryPressure(.warning)]
        let machines = makeMachines(host: host, admission: admission)
        try await machines.addCopyForTesting("dev-box")
        let id = ManualMachineID(library: selected, name: "dev-box")
        await assertThrows(try await machines.start(id))
        XCTAssertEqual(host.launched, [])
        XCTAssertEqual(admission.checks, 1)

        admission.refusal = nil
        try await machines.start(id)
        XCTAssertEqual(admission.checks, 2)
        XCTAssertEqual(host.launched, [id])
        XCTAssertEqual(admission.held, [], "a running guest is counted by the inventory, so its reservation is released")
        XCTAssertEqual(machines.machine(id)?.state, .running)
    }

    func testALaunchThatExitsAtOnceFailsReleasesItsClaimAndCanBeRetriedWithAFreshCheck() async throws {
        let host = FakeManualHost()
        host.libraries[selected] = ["dev-box": .stopped]
        host.launchBehavior = .exits(1)
        let admission = FakeManualAdmission()
        let machines = makeMachines(host: host, admission: admission)
        try await machines.addCopyForTesting("dev-box")
        let id = ManualMachineID(library: selected, name: "dev-box")
        await assertThrows(try await machines.start(id))
        XCTAssertEqual(admission.held, [])
        XCTAssertEqual(machines.machine(id)?.state, .stopped)
        XCTAssertNil(machines.machine(id)?.unavailableReason(.start))

        host.launchBehavior = .runs
        try await machines.start(id)
        XCTAssertEqual(admission.checks, 2)
        XCTAssertEqual(machines.machine(id)?.state, .running)
    }

    func testALaunchThatNeverRunsKeepsItsClaimUntilTartExits() async throws {
        let host = FakeManualHost()
        host.libraries[selected] = ["dev-box": .stopped]
        host.launchBehavior = .hangs
        let admission = FakeManualAdmission()
        let machines = makeMachines(host: host, admission: admission)
        try await machines.addCopyForTesting("dev-box")
        let id = ManualMachineID(library: selected, name: "dev-box")
        await assertThrows(try await machines.start(id))
        XCTAssertEqual(admission.held, ["dev-box"], "a live tart run may still boot, so it stays counted")
        await machines.refresh()
        XCTAssertEqual(machines.machine(id)?.state, .starting)
        await assertThrows(try await machines.start(id))
        XCTAssertEqual(host.launched.count, 1)

        host.lastLaunch?.exitStatus = 0
        await machines.refresh()
        XCTAssertEqual(admission.held, [])
        XCTAssertEqual(machines.machine(id)?.state, .stopped)
    }

    func testTwoStartsAtOnceLaunchOneGuestAndHoldOneSlot() async throws {
        let host = FakeManualHost()
        host.libraries[selected] = ["dev-box": .stopped]
        let admission = FakeManualAdmission()
        admission.delay = .milliseconds(10)
        let machines = makeMachines(host: host, admission: admission)
        try await machines.addCopyForTesting("dev-box")
        let id = ManualMachineID(library: selected, name: "dev-box")
        let first = Task { try await machines.start(id) }
        let second = Task { try await machines.start(id) }
        let outcomes = [await first.result, await second.result]
        XCTAssertEqual(outcomes.filter { if case .success = $0 { true } else { false } }.count, 1)
        XCTAssertEqual(admission.checks, 1)
        XCTAssertEqual(host.launched, [id])
    }

    // `tartelet vm start` refreshes first. A refresh that read the row before the start began writes it back as stopped.
    func testAStartRefusedWhileAnEarlierOneRunsEvenWhenARefreshWroteTheRowBackAsStopped() async throws {
        let host = FakeManualHost()
        host.libraries[selected] = ["dev-box": .stopped]
        let admission = FakeManualAdmission()
        admission.delay = .milliseconds(200)
        let machines = makeMachines(host: host, admission: admission)
        try await machines.addCopyForTesting("dev-box")
        let id = ManualMachineID(library: selected, name: "dev-box")

        let reached = Gate()
        let release = Gate()
        host.beforeSpec = {
            reached.open()
            await release.wait()
        }
        let refresh = Task { await machines.refresh() }
        await reached.wait()
        host.beforeSpec = nil
        let first = Task { try await machines.start(id) }
        while admission.checks == 0 {
            await Task.yield()
        }
        release.open()
        await refresh.value
        XCTAssertEqual(machines.machine(id)?.state, .stopped, "the refresh overwrote the row the start had marked")

        do {
            try await machines.start(id)
            XCTFail("a second start of a VM that is starting must be refused")
        } catch let error as ManualMachineError {
            guard case let .inProgress(message) = error else {
                return XCTFail("Expected an in-progress refusal, got \(error)")
            }
            XCTAssertTrue(message.contains("already starting"), message)
        }
        try await first.value
        XCTAssertEqual(host.launched, [id])
        XCTAssertEqual(admission.checks, 1)
    }

    func testAStartItsCallerAbandonedWhileTheGateWasReadingLaunchesNothingAndReleasesTheClaim() async throws {
        let host = FakeManualHost()
        host.libraries[selected] = ["dev-box": .stopped]
        let admission = FakeManualAdmission()
        let machines = makeMachines(host: host, admission: admission)
        try await machines.addCopyForTesting("dev-box")
        let id = ManualMachineID(library: selected, name: "dev-box")
        do {
            try await machines.start(id, abandoned: { admission.checks > 0 })
            XCTFail("an abandoned start must not complete")
        } catch is CancellationError {}
        XCTAssertEqual(host.launched, [])
        XCTAssertEqual(admission.held, [])
        XCTAssertEqual(machines.machine(id)?.state, .stopped)

        try await machines.start(id)
        XCTAssertEqual(host.launched, [id], "a later start is not blocked by the abandoned one")
    }

    // Runner history and the pools' name check rely on `directories` and the protected names covering a guest that runs.
    func testARefreshDuringAStartKeepsTheGuestItLaunchedCovered() async throws {
        let host = FakeManualHost()
        host.libraries[selected] = ["dev-box": .stopped]
        host.launchBehavior = .hangs
        let machines = ManualMachines(
            host: host, store: FakeManualStore(), admission: FakeManualAdmission(),
            selectedLibrary: { selected }, reservedNames: { [] },
            shutdownTimeout: .milliseconds(20), startTimeout: .milliseconds(400), pollInterval: .milliseconds(5)
        )
        try await machines.addCopyForTesting("dev-box")
        let id = ManualMachineID(library: selected, name: "dev-box")
        let start = Task { try? await machines.start(id) }
        while host.launched.isEmpty {
            await Task.yield()
        }
        await machines.refresh()
        machines.remove(id)
        XCTAssertEqual(machines.directories, [selected + "/vms/dev-box"])
        XCTAssertEqual(machines.protectedNamesInSelectedLibrary, ["dev-box"])
        await start.value
    }

    func testFailedLaunchReleasesItsReservation() async throws {
        let host = FakeManualHost()
        host.libraries[selected] = ["dev-box": .stopped]
        host.launchFailure = "tart was not found"
        let admission = FakeManualAdmission()
        let machines = makeMachines(host: host, admission: admission)
        try await machines.addCopyForTesting("dev-box")
        await assertThrows(try await machines.start(ManualMachineID(library: selected, name: "dev-box")))
        XCTAssertEqual(admission.held, [])
    }

    func testCopyInAnotherLibraryCannotStartUntilThatLibraryIsSelected() async throws {
        let host = FakeManualHost()
        host.libraries[selected] = ["dev-box": .stopped]
        var library = selected
        let machines = ManualMachines(
            host: host, store: FakeManualStore(), admission: FakeManualAdmission(),
            selectedLibrary: { library }, reservedNames: { [] },
            shutdownTimeout: .milliseconds(20), startTimeout: .milliseconds(20), pollInterval: .milliseconds(1)
        )
        try await machines.addCopyForTesting("dev-box")
        library = qa
        await machines.refresh()
        let id = ManualMachineID(library: selected, name: "dev-box")
        XCTAssertNotNil(machines.machine(id)?.unavailableReason(.start))
        await assertThrows(try await machines.start(id))
    }

    func testShutdownIsRequestedNeverForcedAndATimeoutKeepsTheGuestRunning() async throws {
        let host = FakeManualHost()
        host.libraries[selected] = ["dev-box": .running]
        let machines = makeMachines(host: host)
        try await machines.addCopyForTesting("dev-box")
        let id = ManualMachineID(library: selected, name: "dev-box")
        let outcome = try await machines.requestShutdown(id)
        XCTAssertEqual(outcome, .stillRunning)
        XCTAssertEqual(host.shutdownRequests, [id])
        XCTAssertEqual(machines.machine(id)?.state, .running)

        host.shutdownFailure = "the guest agent is not running"
        await assertThrows(try await machines.requestShutdown(id))
        XCTAssertEqual(machines.machine(id)?.state, .running)

        host.shutdownFailure = nil
        host.stopOnShutdown = true
        let stopped = try await machines.requestShutdown(id)
        XCTAssertEqual(stopped, .stopped)
        XCTAssertEqual(machines.machine(id)?.state, .stopped)
    }
}
