@testable import VirtualMachineDomain
import VirtualMachineTestSupport
import XCTest

/// A launcher VM and the guest it runs are one VM: it is listed once, on the launcher's row.
@MainActor
final class LauncherGuestMatchingTests: XCTestCase {
    private let ownGuest = RunningGuest(
        vmDirectory: "process 7",
        spec: GuestSpec(os: .other, cpuCount: 4, memoryBytes: 16 << 30),
        displayName: "Example"
    )
    private let otherGuest = RunningGuest(
        vmDirectory: "process 9",
        spec: GuestSpec(os: .other, cpuCount: 2, memoryBytes: 4 << 30),
        displayName: "Unrelated"
    )

    func testALauncherOwnedGuestIsNotAlsoListedOutsideTart() async throws {
        let world = LauncherWorld(status: "running (pid 1)")
        world.host.otherGuests = [ownGuest, otherGuest]
        try await world.machines.addLauncher(.example(guestName: "Example"))
        await world.machines.refresh()
        XCTAssertEqual(world.machines.machines.map(\.id.name), ["example-vm"])
        XCTAssertEqual(
            world.machines.otherGuests.map(\.displayName), ["Unrelated"],
            "the guest a launcher VM owns must be listed on its row only, never again as outside Tart"
        )
    }

    func testTheRowShowsTheSizeTheGuestReallyRunsWith() async throws {
        let world = LauncherWorld(status: "running (pid 1)")
        world.host.otherGuests = [ownGuest]
        try await world.machines.addLauncher(.example(guestName: "Example"))
        await world.machines.refresh()
        XCTAssertEqual(world.machines.machines.first?.spec, ownGuest.spec)
        world.host.otherGuests = []
        world.vm.status = "stopped"
        await world.machines.refresh()
        let configured = LauncherMachine.example().spec
        XCTAssertEqual(world.machines.machines.first?.spec, configured, "stopped, it shows its configured size")
    }

    func testAGuestIsOnlyClaimedByItsDeclaredNameExactly() async throws {
        let world = LauncherWorld(status: "running (pid 1)")
        let lookalikes = ["Example-VM", "example-vm", "example", "Example "].map { name in
            RunningGuest(vmDirectory: "process \(name)", spec: ownGuest.spec, displayName: name)
        }
        world.host.otherGuests = lookalikes
        try await world.machines.addLauncher(.example(guestName: "Example"))
        await world.machines.refresh()
        XCTAssertEqual(world.machines.otherGuests.count, lookalikes.count, "no fuzzy match: none is named Example")
    }

    func testWithoutADeclaredGuestNameNothingIsClaimedAndTheConfiguredSizeShows() async throws {
        let world = LauncherWorld(status: "running (pid 1)")
        let sameName = RunningGuest(vmDirectory: "process 3", spec: ownGuest.spec, displayName: "example-vm")
        world.host.otherGuests = [sameName, ownGuest]
        try await world.machines.addLauncher(.example())
        await world.machines.refresh()
        XCTAssertEqual(world.machines.otherGuests.count, 2)
        XCTAssertEqual(world.machines.machines.first?.spec, LauncherMachine.example().spec)
    }

    func testAReservationIsReleasedWhenTheNamedGuestRunsNotWhenAnotherGuestAppears() async throws {
        let world = LauncherWorld(settle: .seconds(60))
        world.vm.startRuns = true
        try await world.machines.addLauncher(.example(guestName: "Example"))
        try await world.machines.start(ManualMachineID(launcher: "example-vm"))
        XCTAssertEqual(world.admission.held, ["launcher:example-vm"])
        world.host.otherGuests = [otherGuest]
        await world.machines.refresh()
        XCTAssertEqual(world.admission.held, ["launcher:example-vm"], "an unrelated guest is not this VM")
        world.host.otherGuests = [otherGuest, ownGuest]
        await world.machines.refresh()
        XCTAssertEqual(world.admission.held, [], "its own guest is in the host's inventory, so it is counted once")
    }
}
