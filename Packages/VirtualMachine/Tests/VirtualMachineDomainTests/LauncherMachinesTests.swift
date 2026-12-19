@testable import VirtualMachineDomain
import VirtualMachineTestSupport
import XCTest

@MainActor
final class LauncherMachinesTests: XCTestCase {
    private let selected = "/Example/tart-home"

    // MARK: Status parsing

    func testStatusIsReadFromTheFirstLineSoALauncherMayAppendDetails() {
        let cases: [String: ManualMachineState] = [
            "running (pid 4242)\n{\"event\":\"ready\"}\n": .running,
            "Running\n": .running,
            "stopped\n{\"event\":\"progress\"}": .stopped,
            "not running\n": .stopped,
            "starting\n": .starting,
            "stopping (waiting for the guest)\n": .stopping,
            "  running  \n": .running
        ]
        for (output, expected) in cases {
            XCTAssertEqual(LauncherStatus.state(exitStatus: 0, output: output), expected, output)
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

    func testTheProcessAStatusLineNamesIsReadOnlyFromTheFirstLineAndOnlyWhenItIsOneRealProcess() {
        let cases: [(String, Int32?)] = [
            ("running (pid 4242)\n", 4242),
            ("running (pid 4242)\n{\"event\":\"ready\"}\n", 4242),
            ("starting (pid 77) waiting\n", 77),
            ("Running (PID 42)\n", 42),
            ("running\n(pid 4242)\n", nil),
            ("running\n", nil),
            ("running (pid )\n", nil),
            ("running (pid 42x)\n", nil),
            ("running (pid 42\n", nil),
            ("running (pid 1)\n", nil),
            ("running (pid 0)\n", nil),
            ("running (pid 99999999999)\n", nil),
            ("", nil)
        ]
        for (output, expected) in cases {
            XCTAssertEqual(LauncherStatus.processID(output: output), expected, output.debugDescription)
        }
    }

    // MARK: Listing

    func testLauncherVMIsListedWithItsLiveStateAndConfiguredSizeAndNeverOffersAWindow() async throws {
        let world = LauncherWorld(status: "running (pid 1)")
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
        let world = LauncherWorld()
        try await world.machines.addLauncher(.example())
        world.vm.statusExit = 1
        await world.machines.refresh()
        let machine = try XCTUnwrap(world.machines.machine(.init(launcher: "example-vm")))
        guard case .unknown = machine.state else {
            return XCTFail("expected unknown, got \(machine.state)")
        }
        XCTAssertNotNil(machine.unavailableReason(.start))
        XCTAssertNotNil(machine.unavailableReason(.shutDown))
        await expectFailure(try await world.machines.start(machine.id))
        XCTAssertEqual(world.admission.checks, 0)
        XCTAssertFalse(world.launcher.ran.contains(LauncherMachine.example().startCommand))
    }

    func testAStatusCommandThatHangsReadsAsUnknownByNameAndTheRestStillRefresh() async throws {
        let world = LauncherWorld()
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
        let world = LauncherWorld()
        try await world.machines.addLauncher(.example(cpuCount: 6, memoryBytes: 16 << 30))
        let id = ManualMachineID(launcher: "example-vm")
        await world.machines.refresh()
        try await world.machines.start(id)
        XCTAssertEqual(world.admission.admittedSpecs, [GuestSpec(os: .other, cpuCount: 6, memoryBytes: 16 << 30)])
        XCTAssertEqual(world.launcher.ran.filter { $0 == LauncherMachine.example().startCommand }.count, 1)
        XCTAssertEqual(world.machines.machine(id)?.state, .running)
    }

    func testStartRefusedByTheGateNamesTheReasonAndRunsNothing() async throws {
        let world = LauncherWorld(refusal: [.memoryPressure(.critical)])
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
            let shortfalls = refusal.reasons.filter { if case .shortfall = $0 { true } else { false } }
            XCTAssertFalse(shortfalls.isEmpty, "\(refusal.reasons)")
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
        let world = LauncherWorld()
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
        let world = LauncherWorld()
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
        let world = LauncherWorld(settle: .milliseconds(100))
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
        let world = LauncherWorld(settle: .seconds(60))
        try await world.machines.addLauncher(.example())
        let id = ManualMachineID(launcher: "example-vm")
        try await world.machines.start(id)
        XCTAssertEqual(world.admission.held, ["launcher:example-vm"], "running is not yet in the host's inventory")
        await world.machines.refresh()
        XCTAssertEqual(world.admission.held, ["launcher:example-vm"])
        let spec = GuestSpec(os: .other, cpuCount: 2, memoryBytes: 8 << 30)
        world.host.otherGuests = [RunningGuest(vmDirectory: "process 7", spec: spec, displayName: "Example")]
        await world.machines.refresh()
        XCTAssertEqual(world.admission.held, [], "the guest is counted by its own QEMU options now")
    }

    func testASecondStartWhileOneRunsIsRefused() async throws {
        let world = LauncherWorld(admissionDelay: .milliseconds(30))
        try await world.machines.addLauncher(.example())
        let id = ManualMachineID(launcher: "example-vm")
        let first = Task { try await world.machines.start(id) }
        try await Task.sleep(for: .milliseconds(5))
        await expectFailure(try await world.machines.start(id))
        try await first.value
        XCTAssertEqual(world.launcher.ran.filter { $0 == LauncherMachine.example().startCommand }.count, 1)
    }
}
