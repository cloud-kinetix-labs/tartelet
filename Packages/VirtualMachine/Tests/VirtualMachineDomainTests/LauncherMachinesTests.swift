@testable import VirtualMachineDomain
import VirtualMachineTestSupport
import XCTest

@MainActor
final class LauncherMachinesTests: XCTestCase {
    private let selected = "/Example/tart-home"

    // MARK: Status parsing

    func testStatusIsReadFromTheFirstLineSoALauncherMayAppendDetails() {
        let cases: [(Int32, String, ManualMachineState)] = [
            (0, "running (pid 4242)\n{\"event\":\"ready\"}\n", .running),
            (0, "Running\n", .running),
            (0, "stopped\n{\"event\":\"progress\"}", .stopped),
            (0, "not running\n", .stopped),
            (0, "starting\n", .starting),
            (0, "stopping (waiting for the guest)\n", .stopping),
            (0, "  running  \n", .running)
        ]
        for (exit, output, expected) in cases {
            XCTAssertEqual(LauncherStatus.state(exitStatus: exit, output: output), expected, output)
        }
    }

    func testStatusThatIsNeitherRunningNorStoppedIsUnknownNotGuessed() {
        for output in ["", "\n", "ok\n", "runningish\n", "no such vm\nrunning\n"] {
            guard case .unknown = LauncherStatus.state(exitStatus: 0, output: output) else {
                return XCTFail("\(output.debugDescription) must not read as a state")
            }
        }
        guard case let .unknown(reason) = LauncherStatus.state(exitStatus: 3, output: "running\n") else {
            return XCTFail("a failing status command says nothing about the VM, whatever it printed")
        }
        XCTAssertTrue(reason.contains("status 3"))
    }

    // MARK: Listing

    func testLauncherVMIsListedWithItsLiveStateAndConfiguredSizeAndNeverOffersAWindow() async throws {
        let world = World(status: "running (pid 1)")
        try await world.machines.addLauncher(.example())
        await world.machines.refresh()
        let machine = try XCTUnwrap(world.machines.machine(.init(launcher: "example-vm")))
        XCTAssertEqual(machine.ownership, .launcher)
        XCTAssertEqual(machine.state, .running)
        XCTAssertEqual(machine.spec, GuestSpec(os: .other, cpuCount: 2, memoryBytes: 8 << 30))
        XCTAssertNil(machine.unavailableReason(.shutDown))
        XCTAssertNotNil(machine.unavailableReason(.start))
        XCTAssertNotNil(machine.unavailableReason(.open))
        XCTAssertEqual(world.machines.directories, [], "a launcher VM has no Tart directory")
        XCTAssertEqual(world.machines.protectedNamesInSelectedLibrary, [])

        world.vm.status = "stopped"
        await world.machines.refresh()
        XCTAssertEqual(world.machines.machine(machine.id)?.state, .stopped)
        XCTAssertNil(world.machines.machine(machine.id)?.unavailableReason(.start))
        XCTAssertNotNil(world.machines.machine(machine.id)?.unavailableReason(.shutDown))
    }

    func testAStatusCommandThatFailsMakesTheStateUnknownAndBlocksStartAndShutDown() async throws {
        let world = World()
        try await world.machines.addLauncher(.example())
        world.vm.statusExit = 1
        await world.machines.refresh()
        let machine = try XCTUnwrap(world.machines.machine(.init(launcher: "example-vm")))
        guard case .unknown = machine.state else {
            return XCTFail("expected unknown, got \(machine.state)")
        }
        XCTAssertNotNil(machine.unavailableReason(.start))
        XCTAssertNotNil(machine.unavailableReason(.shutDown))
        await assertThrows(try await world.machines.start(machine.id))
        XCTAssertEqual(world.admission.checks, 0)
        XCTAssertFalse(world.launcher.ran.contains(LauncherMachine.example().startCommand))
    }

    func testAStatusCommandThatHangsReadsAsUnknownByNameAndTheRestStillRefresh() async throws {
        let world = World()
        try await world.machines.addLauncher(.example())
        world.vm.statusTimesOut = true
        await world.machines.refresh()
        guard case let .unknown(reason) = world.machines.machine(.init(launcher: "example-vm"))?.state else {
            return XCTFail("expected unknown")
        }
        XCTAssertTrue(reason.contains("did not answer"))
    }

    // MARK: Start and the capacity gate

    func testStartChecksCapacityForTheConfiguredSizeThenRunsTheStartCommand() async throws {
        let world = World()
        try await world.machines.addLauncher(.example(cpuCount: 6, memoryBytes: 16 << 30))
        let id = ManualMachineID(launcher: "example-vm")
        await world.machines.refresh()
        try await world.machines.start(id)
        XCTAssertEqual(world.admission.admittedSpecs, [GuestSpec(os: .other, cpuCount: 6, memoryBytes: 16 << 30)])
        XCTAssertEqual(world.launcher.ran.filter { $0 == LauncherMachine.example().startCommand }.count, 1)
        XCTAssertEqual(world.machines.machine(id)?.state, .running)
    }

    func testStartRefusedByTheGateNamesTheReasonAndRunsNothing() async throws {
        let world = World(refusal: [.memoryPressure(.critical)])
        try await world.machines.addLauncher(.example())
        let id = ManualMachineID(launcher: "example-vm")
        do {
            try await world.machines.start(id)
            XCTFail("the gate must refuse")
        } catch let refusal as CapacityRefusal {
            XCTAssertEqual(refusal.reasons, [.memoryPressure(.critical)])
            XCTAssertTrue(refusal.localizedDescription.contains("Memory pressure is critical"))
        }
        XCTAssertFalse(world.launcher.ran.contains(LauncherMachine.example().startCommand))
        XCTAssertEqual(world.admission.held, [])
        XCTAssertEqual(world.machines.machine(id)?.state, .stopped)
    }

    func testTheRealGateRefusesALauncherVMThatDoesNotFitAndCountsOneThatDoes() async throws {
        let snapshot = HostSnapshot.dedicated()
        let admission = HostCapacityAdmission(snapshotProvider: FakeSnapshotProvider(snapshot), logger: SilentLogger())
        let launcher = FakeLauncherHost()
        let big = LauncherMachine.example("big-vm", cpuCount: 8, memoryBytes: 40 << 30)
        let fits = LauncherMachine.example("fits-vm", cpuCount: 4, memoryBytes: 16 << 30)
        let other = LauncherMachine.example("other-vm", cpuCount: 4, memoryBytes: 16 << 30)
        for machine in [big, fits, other] {
            launcher.add(machine)
        }
        let machines = ManualMachines(
            host: FakeManualHost(), store: FakeManualStore(), admission: admission,
            selectedLibrary: { [selected] in selected }, reservedNames: { [] },
            shutdownTimeout: .milliseconds(20), startTimeout: .milliseconds(20), pollInterval: .milliseconds(1),
            launcherHost: launcher, launcherStore: FakeLauncherStore()
        )
        for machine in [big, fits, other] {
            try await machines.addLauncher(machine)
        }
        do {
            try await machines.start(big.id)
            XCTFail("40 GiB cannot fit a 36 GiB host")
        } catch let refusal as CapacityRefusal {
            XCTAssertTrue(refusal.reasons.contains { if case .shortfall = $0 { true } else { false } }, "\(refusal.reasons)")
        }
        XCTAssertFalse(launcher.ran.contains(big.startCommand))

        try await machines.start(fits.id)
        do {
            try await machines.start(other.id)
            XCTFail("the first VM's reservation must count against the second")
        } catch is CapacityRefusal {}
        XCTAssertFalse(launcher.ran.contains(other.startCommand))
        let reserved = await admission.reservedSlots
        XCTAssertEqual(reserved, ["launcher:fits-vm"])
    }

    func testStartCommandExitingNonZeroFailsWithItsLastLineAndReleasesTheReservation() async throws {
        let world = World()
        try await world.machines.addLauncher(.example())
        world.vm.startExit = 1
        world.vm.startOutput = "starting\nhelper did not start; see its log\n"
        let id = ManualMachineID(launcher: "example-vm")
        do {
            try await world.machines.start(id)
            XCTFail("a failed start command is a failed start")
        } catch let error as ManualMachineError {
            guard case let .startFailed(message) = error else {
                return XCTFail("\(error)")
            }
            XCTAssertTrue(message.contains("example-vm"))
            XCTAssertTrue(message.contains("status 1"))
            XCTAssertTrue(message.contains("helper did not start; see its log"))
        }
        XCTAssertEqual(world.admission.held, [])
        XCTAssertEqual(world.machines.machine(id)?.state, .stopped)
    }

    func testStartCommandThatNeverEndsIsReportedByNameWithTheVMLeftAlone() async throws {
        let world = World()
        try await world.machines.addLauncher(.example())
        world.vm.startTimesOut = true
        do {
            try await world.machines.start(.init(launcher: "example-vm"))
            XCTFail("a hung start command must time out")
        } catch let error as ManualMachineError {
            guard case let .commandTimedOut(message) = error else {
                return XCTFail("\(error)")
            }
            XCTAssertTrue(message.contains("start command of example-vm"))
        }
        XCTAssertEqual(world.admission.held, [])
    }

    func testStartThatNeverReachesRunningKeepsItsReservationUntilItExpires() async throws {
        let world = World(settle: .milliseconds(100))
        try await world.machines.addLauncher(.example())
        world.vm.startRuns = false
        let id = ManualMachineID(launcher: "example-vm")
        do {
            try await world.machines.start(id)
            XCTFail("a status that never says running is a failed start")
        } catch let error as ManualMachineError {
            guard case let .commandTimedOut(message) = error else {
                return XCTFail("\(error)")
            }
            XCTAssertTrue(message.contains("example-vm"))
        }
        XCTAssertEqual(world.admission.held, ["launcher:example-vm"])
        try await Task.sleep(for: .milliseconds(200))
        await world.machines.refresh()
        XCTAssertEqual(world.admission.held, [])
    }

    func testReservationIsHeldUntilTheHostSeesTheGuestThenReleased() async throws {
        let world = World(settle: .seconds(60))
        try await world.machines.addLauncher(.example())
        let id = ManualMachineID(launcher: "example-vm")
        try await world.machines.start(id)
        XCTAssertEqual(world.admission.held, ["launcher:example-vm"], "running is not yet counted by the host's inventory")
        await world.machines.refresh()
        XCTAssertEqual(world.admission.held, ["launcher:example-vm"])
        world.host.otherGuests = [RunningGuest(vmDirectory: "process 7", spec: GuestSpec(os: .other, cpuCount: 2, memoryBytes: 8 << 30), displayName: "Example")]
        await world.machines.refresh()
        XCTAssertEqual(world.admission.held, [], "the guest is counted by its own QEMU options now")
    }

    func testASecondStartWhileOneRunsIsRefused() async throws {
        let world = World(admissionDelay: .milliseconds(30))
        try await world.machines.addLauncher(.example())
        let id = ManualMachineID(launcher: "example-vm")
        let first = Task { try await world.machines.start(id) }
        try await Task.sleep(for: .milliseconds(5))
        await assertThrows(try await world.machines.start(id))
        try await first.value
        XCTAssertEqual(world.launcher.ran.filter { $0 == LauncherMachine.example().startCommand }.count, 1)
    }

    // MARK: Shut down

    func testShutDownCallsTheStopCommandAndWaitsForStatusToSayStopped() async throws {
        let world = World(status: "running (pid 1)")
        try await world.machines.addLauncher(.example())
        let id = ManualMachineID(launcher: "example-vm")
        await world.machines.refresh()
        let outcome = try await world.machines.requestShutdown(id)
        XCTAssertEqual(outcome, .stopped)
        XCTAssertEqual(world.launcher.ran.filter { $0 == LauncherMachine.example().stopCommand }.count, 1)
        XCTAssertEqual(world.machines.machine(id)?.state, .stopped)
        XCTAssertEqual(world.host.shutdownRequests, [], "Tart's shutdown path is never used for a launcher VM")
    }

    func testShutDownWhoseStatusNeverSaysStoppedReportsStillRunningAndLeavesTheVMAlone() async throws {
        let world = World(status: "running (pid 1)")
        try await world.machines.addLauncher(.example())
        world.vm.stopStops = false
        let id = ManualMachineID(launcher: "example-vm")
        await world.machines.refresh()
        let outcome = try await world.machines.requestShutdown(id)
        XCTAssertEqual(outcome, .stillRunning)
        XCTAssertEqual(world.machines.machine(id)?.state, .running)
        XCTAssertGreaterThan(world.vm.statusReads, 2, "it kept asking until its wait ended")
    }

    func testStopCommandThatNeverEndsIsReportedByNameAndNotKilledByTartelet() async throws {
        let world = World(status: "running (pid 1)")
        try await world.machines.addLauncher(.example())
        world.vm.stopTimesOut = true
        let id = ManualMachineID(launcher: "example-vm")
        await world.machines.refresh()
        do {
            _ = try await world.machines.requestShutdown(id)
            XCTFail("a hung stop command must time out")
        } catch let error as ManualMachineError {
            guard case let .commandTimedOut(message) = error else {
                return XCTFail("\(error)")
            }
            XCTAssertTrue(message.contains("stop command of example-vm"))
            XCTAssertTrue(message.contains("The VM itself was not touched"))
        }
        XCTAssertEqual(world.machines.machine(id)?.state, .running)
    }

    func testStopCommandExitingNonZeroSurfacesTheLaunchersOwnRefusal() async throws {
        let world = World(status: "running (pid 1)")
        try await world.machines.addLauncher(.example())
        world.vm.stopExit = 3
        world.vm.stopOutput = "refusing to stop example-vm, it is in use\n"
        let id = ManualMachineID(launcher: "example-vm")
        await world.machines.refresh()
        do {
            _ = try await world.machines.requestShutdown(id)
            XCTFail("a refusing launcher is a refused shutdown")
        } catch let error as ManualMachineError {
            guard case let .stopFailed(message) = error else {
                return XCTFail("\(error)")
            }
            XCTAssertTrue(message.contains("status 3"))
            XCTAssertTrue(message.contains("refusing to stop example-vm, it is in use"))
        }
        XCTAssertEqual(world.machines.machine(id)?.state, .running)
    }

    // MARK: The saved setting

    func testLauncherVMsAreSavedApartFromTheListAndComeBackAfterARestart() async throws {
        let world = World()
        try await world.machines.addLauncher(.example())
        XCTAssertEqual(world.launcherStore.saved, [.example()])
        XCTAssertEqual(world.store.saves, 0, "the Tart references file is not touched")

        let relaunched = ManualMachines(
            host: world.host, store: world.store, admission: world.admission,
            selectedLibrary: { [selected] in selected }, reservedNames: { [] },
            launcherHost: world.launcher, launcherStore: world.launcherStore
        )
        await relaunched.refresh()
        XCTAssertEqual(relaunched.machines.map(\.id), [ManualMachineID(launcher: "example-vm")])

        relaunched.remove(ManualMachineID(launcher: "example-vm"))
        XCTAssertEqual(world.launcherStore.saved, [])
        XCTAssertEqual(relaunched.machines, [])
        XCTAssertTrue(world.launcher.ran.allSatisfy { $0 == LauncherMachine.example().statusCommand }, "removing never runs the stop command")
    }

    func testIncompleteOrDuplicateOrRunnerNamedEntriesAreRefusedAndNothingIsSaved() async throws {
        let world = World(reserved: ["template"])
        try await world.machines.addLauncher(.example())
        var noCommand = LauncherMachine.example("second-vm")
        noCommand.stopCommand = "  "
        var noSize = LauncherMachine.example("third-vm")
        noSize.memoryBytes = 0
        for bad in [LauncherMachine.example(), noCommand, noSize, .example("template"), .example("a/b"), .example("")] {
            await assertThrows(try await world.machines.addLauncher(bad), bad.name)
        }
        XCTAssertEqual(world.launcherStore.saved, [.example()])
        XCTAssertEqual(world.machines.machines.count, 1)
    }

    func testUnreadableLauncherFileIsLeftAloneAndBlocksSaving() async throws {
        let world = World()
        world.launcherStore.loadFailure = "not valid JSON"
        let machines = ManualMachines(
            host: world.host, store: world.store, admission: world.admission,
            selectedLibrary: { [selected] in selected }, reservedNames: { [] },
            launcherHost: world.launcher, launcherStore: world.launcherStore
        )
        XCTAssertNotNil(machines.storeProblem)
        await assertThrows(try await machines.addLauncher(.example()))
        XCTAssertEqual(world.launcherStore.saves, 0)
    }

    func testABuildWithoutLauncherSupportRefusesToAddOne() async throws {
        let machines = ManualMachines(
            host: FakeManualHost(), store: FakeManualStore(), admission: FakeManualAdmission(),
            selectedLibrary: { [selected] in selected }, reservedNames: { [] }
        )
        await assertThrows(try await machines.addLauncher(.example()))
    }
}

private extension LauncherMachinesTests {
    @MainActor
    struct World {
        let host = FakeManualHost()
        let store = FakeManualStore()
        let launcherStore = FakeLauncherStore()
        let admission: FakeManualAdmission
        let launcher = FakeLauncherHost()
        let machines: ManualMachines
        let vm: FakeLauncherHost.VM

        init(
            status: String = "stopped",
            refusal: [CapacityHoldReason]? = nil,
            admissionDelay: Duration? = nil,
            settle: Duration = .milliseconds(10),
            reserved: Set<String> = []
        ) {
            admission = FakeManualAdmission(refusal: refusal)
            admission.delay = admissionDelay
            vm = launcher.add(.example(), status: status)
            machines = ManualMachines(
                host: host, store: store, admission: admission,
                selectedLibrary: { "/Example/tart-home" }, reservedNames: { reserved },
                shutdownTimeout: .milliseconds(30), startTimeout: .milliseconds(30), pollInterval: .milliseconds(1),
                launcherHost: launcher, launcherStore: launcherStore, statusTimeout: .milliseconds(30), launcherSettle: settle
            )
        }
    }

    func assertThrows(_ expression: @autoclosure () async throws -> some Any, _ message: String = "", line: UInt = #line) async {
        do {
            _ = try await expression()
            XCTFail("Expected an error \(message)", line: line)
        } catch {}
    }
}
