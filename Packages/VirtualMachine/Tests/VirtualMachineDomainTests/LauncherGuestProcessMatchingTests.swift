@testable import VirtualMachineDomain
import VirtualMachineTestSupport
import XCTest

/// A launcher's status line may name its own process, as in `running (pid 40)`. That is a fact about the VM, not a guess
/// from a name: the guest started under that process is the VM's, whatever it is called.
@MainActor
final class LauncherGuestProcessMatchingTests: XCTestCase {
    private let otherGuest = RunningGuest(
        vmDirectory: "process 9",
        spec: GuestSpec(os: .other, cpuCount: 2, memoryBytes: 4 << 30),
        displayName: "Unrelated",
        processLineage: [99]
    )

    private func startedUnder(_ processes: [Int32], pid: Int, name: String? = "Example Desk", memory: UInt64 = 16 << 30) -> RunningGuest {
        RunningGuest(
            vmDirectory: "process \(pid)", spec: GuestSpec(os: .other, cpuCount: 8, memoryBytes: memory),
            displayName: name, processLineage: processes
        )
    }

    func testAGuestStartedUnderTheProcessTheStatusNamesIsTheVMsOwnWhateverItIsCalled() async throws {
        let world = LauncherWorld(status: "running (pid 40)")
        let own = startedUnder([41, 40], pid: 43)
        world.host.otherGuests = [own, otherGuest]
        try await world.machines.addLauncher(.example(guestName: "Example"))
        await world.machines.refresh()
        XCTAssertEqual(world.machines.otherGuests.map(\.displayName), ["Unrelated"], "its own guest is on its row, not listed again")
        XCTAssertEqual(world.machines.machines.first?.spec, own.spec, "the row shows the size the guest really runs with")
    }

    func testAStatusThatNamesTheGuestsOwnProcessClaimsIt() async throws {
        let world = LauncherWorld(status: "running (pid 43)")
        let own = startedUnder([43, 41], pid: 43)
        world.host.otherGuests = [own, otherGuest]
        try await world.machines.addLauncher(.example(guestName: "Example"))
        await world.machines.refresh()
        XCTAssertEqual(world.machines.otherGuests.map(\.displayName), ["Unrelated"], "a pid-file launcher names the guest's own process")
        XCTAssertEqual(world.machines.machines.first?.spec, own.spec)
    }

    func testAProcessTwoVMsNameIsNotGuessedBetween() async throws {
        let world = LauncherWorld(status: "running (pid 40)")
        _ = world.launcher.add(.example("second-vm"), status: "running (pid 40)")
        world.host.otherGuests = [startedUnder([40], pid: 43)]
        try await world.machines.addLauncher(.example(guestName: "Example"))
        try await world.machines.addLauncher(.example("second-vm", guestName: "Second"))
        await world.machines.refresh()
        XCTAssertEqual(world.machines.otherGuests.count, 1, "two VMs name one process, so neither owns what runs under it")
    }

    func testWhichVMClaimsFirstDoesNotChangeWhoOwnsWhat() async throws {
        let first = startedUnder([43, 40], pid: 43, name: "Example Desk", memory: 4 << 30)
        let second = startedUnder([44, 40], pid: 44, name: "Example Lab", memory: 6 << 30)
        for order in [["example-vm", "second-vm"], ["second-vm", "example-vm"]] {
            let world = LauncherWorld(status: "running (pid 40)")
            _ = world.launcher.add(.example("second-vm"), status: "running (pid 43)")
            world.host.otherGuests = [first, second]
            for name in order {
                try await world.machines.addLauncher(.example(name, guestName: "Declared \(name)"))
            }
            await world.machines.refresh()
            XCTAssertEqual(world.machines.otherGuests, [], "\(order): the one VM that names the app process is left with the guest the other did not take")
            let specs = Dictionary(uniqueKeysWithValues: world.machines.machines.map { ($0.id.name, $0.spec) })
            XCTAssertEqual(specs["second-vm"], first.spec, "\(order)")
            XCTAssertEqual(specs["example-vm"], second.spec, "\(order)")
        }
    }

    func testAVMWithNoDeclaredNameOwnsTheGuestStartedUnderItsProcessToo() async throws {
        let world = LauncherWorld(status: "running (pid 40)")
        let own = startedUnder([40], pid: 43)
        world.host.otherGuests = [own]
        try await world.machines.addLauncher(.example())
        await world.machines.refresh()
        XCTAssertEqual(world.machines.otherGuests, [])
        XCTAssertEqual(world.machines.machines.first?.spec, own.spec)
    }

    func testAGuestWithTheDeclaredNameIsClaimedBeforeAnyGuestUnderTheProcess() async throws {
        let world = LauncherWorld(status: "running (pid 40)")
        let named = RunningGuest(vmDirectory: "process 7", spec: GuestSpec(os: .other, cpuCount: 2, memoryBytes: 2 << 30), displayName: "Example")
        let underProcess = startedUnder([40], pid: 43, name: "Elsewhere")
        world.host.otherGuests = [named, underProcess]
        try await world.machines.addLauncher(.example(guestName: "Example"))
        await world.machines.refresh()
        XCTAssertEqual(world.machines.machines.first?.spec, named.spec, "the name the operator declared wins")
        XCTAssertEqual(world.machines.otherGuests.map(\.displayName), ["Elsewhere"])
    }

    func testNothingIsClaimedByProcessWithoutAPidOrWhileTheVMIsNotRunning() async throws {
        let world = LauncherWorld(status: "running")
        world.host.otherGuests = [startedUnder([40], pid: 43)]
        try await world.machines.addLauncher(.example(guestName: "Example"))
        await world.machines.refresh()
        XCTAssertEqual(world.machines.otherGuests.count, 1, "a status line that names no process claims nothing")
        world.vm.status = "stopped (pid 40)"
        await world.machines.refresh()
        XCTAssertEqual(world.machines.otherGuests.count, 1, "a VM that is not running owns no guest")
        XCTAssertEqual(world.machines.machines.first?.spec, LauncherMachine.example().spec)
    }

    func testTwoGuestsUnderOneProcessAreNeverGuessedBetween() async throws {
        let world = LauncherWorld(status: "running (pid 40)")
        world.host.otherGuests = [startedUnder([40], pid: 43), startedUnder([40], pid: 44, name: "Example Lab")]
        try await world.machines.addLauncher(.example(guestName: "Example"))
        await world.machines.refresh()
        XCTAssertEqual(world.machines.otherGuests.count, 2, "which one is the VM's own is not known, so both stay listed")
        XCTAssertEqual(world.machines.machines.first?.spec, LauncherMachine.example().spec)
    }

    func testAReservationIsReleasedWhenTheGuestUnderTheProcessRuns() async throws {
        let world = LauncherWorld(settle: .seconds(60))
        world.vm.startRuns = true
        try await world.machines.addLauncher(.example(guestName: "Example"))
        try await world.machines.start(ManualMachineID(launcher: "example-vm"))
        XCTAssertEqual(world.admission.held, ["launcher:example-vm"])
        world.vm.status = "running (pid 40)"
        world.host.otherGuests = [otherGuest]
        await world.machines.refresh()
        XCTAssertEqual(world.admission.held, ["launcher:example-vm"], "an unrelated guest is not this VM")
        world.host.otherGuests = [otherGuest, startedUnder([40], pid: 43)]
        await world.machines.refresh()
        XCTAssertEqual(world.admission.held, [], "its own guest is in the host's inventory, so it is counted once")
    }
}
