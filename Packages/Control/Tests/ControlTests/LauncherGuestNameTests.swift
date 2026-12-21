import Foundation
import VirtualMachineDomain
import XCTest

/// The guest a launcher VM really runs, which a plan must name in `--guest-name`, not the name saved on the VM.
@MainActor
final class LauncherGuestNameTests: XCTestCase {
    private let size = GuestSpec(os: .other, cpuCount: 4, memoryBytes: 16 << 30)

    func testTheRunningGuestsOwnNameIsReadEvenWhenTheSavedNameMatchesNothing() async throws {
        let world = World()
        world.launcher.add(.example(), status: "running (pid 5)")
        world.host.otherGuests = [
            RunningGuest(vmDirectory: "process 7", spec: size, displayName: "Real Guest Name", processLineage: [7, 5]),
            RunningGuest(vmDirectory: "process 9", spec: size, displayName: "Unrelated", processLineage: [9])
        ]
        try await world.manualMachines.addLauncher(.example(guestName: "Saved Name"))
        let names = await world.manualMachines.ownGuestNames()
        XCTAssertEqual(names, ["example-vm": "Real Guest Name"])
    }

    func testAStoppedLauncherVMHasNoRunningGuestName() async throws {
        let world = World()
        world.launcher.add(.example())
        world.host.otherGuests = [RunningGuest(vmDirectory: "process 7", spec: size, displayName: "Real Guest Name", processLineage: [7])]
        try await world.manualMachines.addLauncher(.example(guestName: "Saved Name"))
        let names = await world.manualMachines.ownGuestNames()
        XCTAssertTrue(names.isEmpty, "\(names)")
    }

    func testReadingTheNamesChangesNothingOnTheList() async throws {
        let world = World()
        world.launcher.add(.example(), status: "running (pid 5)")
        world.host.otherGuests = [RunningGuest(vmDirectory: "process 7", spec: size, displayName: "Real Guest Name", processLineage: [5])]
        try await world.manualMachines.addLauncher(.example())
        let saves = world.manualStore.saves
        _ = await world.manualMachines.ownGuestNames()
        XCTAssertEqual(world.manualStore.saves, saves)
    }
}
