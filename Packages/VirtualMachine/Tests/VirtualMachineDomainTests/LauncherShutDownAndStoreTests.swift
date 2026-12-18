@testable import VirtualMachineDomain
import VirtualMachineTestSupport
import XCTest

@MainActor
final class LauncherShutDownAndStoreTests: XCTestCase {
    private let selected = "/Example/tart-home"

    // MARK: Shut down

    func testShutDownCallsTheStopCommandAndWaitsForStatusToSayStopped() async throws {
        let world = LauncherWorld(status: "running (pid 1)")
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
        let world = LauncherWorld(status: "running (pid 1)")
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
        let world = LauncherWorld(status: "running (pid 1)")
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
        let world = LauncherWorld(status: "running (pid 1)")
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
        let world = LauncherWorld()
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
        let statusOnly = world.launcher.ran.allSatisfy { $0 == LauncherMachine.example().statusCommand }
        XCTAssertTrue(statusOnly, "removing never runs the stop command")
    }

    func testIncompleteOrDuplicateOrRunnerNamedEntriesAreRefusedAndNothingIsSaved() async throws {
        let world = LauncherWorld(reserved: ["template"])
        try await world.machines.addLauncher(.example())
        var noCommand = LauncherMachine.example("second-vm")
        noCommand.stopCommand = "  "
        var noSize = LauncherMachine.example("third-vm")
        noSize.memoryBytes = 0
        for bad in [LauncherMachine.example(), noCommand, noSize, .example("template"), .example("a/b"), .example("")] {
            await expectFailure(try await world.machines.addLauncher(bad), bad.name)
        }
        XCTAssertEqual(world.launcherStore.saved, [.example()])
        XCTAssertEqual(world.machines.machines.count, 1)
    }

    func testUnreadableLauncherFileIsLeftAloneAndBlocksSaving() async throws {
        let world = LauncherWorld()
        world.launcherStore.loadFailure = "not valid JSON"
        let machines = ManualMachines(
            host: world.host, store: world.store, admission: world.admission,
            selectedLibrary: { [selected] in selected }, reservedNames: { [] },
            launcherHost: world.launcher, launcherStore: world.launcherStore
        )
        XCTAssertNotNil(machines.storeProblem)
        await expectFailure(try await machines.addLauncher(.example()))
        XCTAssertEqual(world.launcherStore.saves, 0)
    }

    func testABuildWithoutLauncherSupportRefusesToAddOne() async throws {
        let machines = ManualMachines(
            host: FakeManualHost(), store: FakeManualStore(), admission: FakeManualAdmission(),
            selectedLibrary: { [selected] in selected }, reservedNames: { [] }
        )
        await expectFailure(try await machines.addLauncher(.example()))
    }
}
