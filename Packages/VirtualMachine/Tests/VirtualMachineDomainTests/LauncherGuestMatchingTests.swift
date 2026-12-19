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

    private let qaLibrary = "/Volumes/Lab/tart-home"

    private func runningTartGuest(_ world: LauncherWorld, named name: String) {
        world.host.libraries[qaLibrary] = [name: .running]
        world.host.libraries["/Example/tart-home"] = [:]
        world.host.running = [ManualMachineID(library: qaLibrary, name: name)]
    }

    func testATartGuestALauncherRunsIsItsRowNotASecondExternalOne() async throws {
        let world = LauncherWorld(status: "running (pid 1)")
        runningTartGuest(world, named: "example-vm")
        try await world.machines.addLauncher(.example())
        await world.machines.refresh()
        XCTAssertEqual(world.machines.machines.map(\.id.name), ["example-vm"], "one row for the VM, not a launcher row and an external one")
        XCTAssertEqual(world.machines.machines.first?.ownership, .launcher)
        XCTAssertEqual(world.store.saved.references, [], "the guest is not saved as a second machine")
        XCTAssertEqual(world.store.saved.dismissed, [], "and nothing has to be dismissed to keep it away")
    }

    func testTheGuestNameCanDifferFromTheLaunchersName() async throws {
        let world = LauncherWorld(status: "running (pid 1)")
        runningTartGuest(world, named: "qa-disk")
        try await world.machines.addLauncher(.example(guestName: "qa-disk"))
        await world.machines.refresh()
        XCTAssertEqual(world.machines.machines.map(\.id.name), ["example-vm"])
        XCTAssertEqual(world.store.saved.references, [])
    }

    func testAnUnrelatedTartGuestStillGetsItsOwnRow() async throws {
        let world = LauncherWorld(status: "running (pid 1)")
        runningTartGuest(world, named: "other-desk")
        try await world.machines.addLauncher(.example())
        await world.machines.refresh()
        XCTAssertEqual(Set(world.machines.machines.map(\.id.name)), ["example-vm", "other-desk"])
    }

    func testAReferenceSavedBeforeIsNotListedBesideTheLauncherAndComesBackWithoutIt() async throws {
        let world = LauncherWorld(status: "running (pid 1)")
        runningTartGuest(world, named: "example-vm")
        await world.machines.refresh()
        XCTAssertEqual(world.machines.machines.map(\.ownership), [.external], "found while no launcher VM claimed it")
        try await world.machines.addLauncher(.example())
        await world.machines.refresh()
        XCTAssertEqual(world.machines.machines.map(\.ownership), [.launcher], "listed once, as the launcher VM")
        XCTAssertEqual(world.store.saved.references.count, 1, "the saved reference is hidden, not deleted")
        world.host.libraries[qaLibrary] = [:]
        world.host.deletedLibraries = [qaLibrary]
        await world.machines.refresh()
        XCTAssertEqual(world.store.saved.references.count, 1, "not even a vanished library prunes a reference that is hidden")
        world.host.libraries[qaLibrary] = ["example-vm": .running]
        world.host.deletedLibraries = []

        world.machines.remove(ManualMachineID(launcher: "example-vm"))
        await world.machines.refresh()
        XCTAssertEqual(world.machines.machines.map(\.ownership), [.external], "without the launcher VM it is listed again")
    }

    func testAPersistentCopyIsNeverHiddenByALauncherOfTheSameName() async throws {
        let world = LauncherWorld(status: "stopped")
        world.host.libraries["/Example/tart-home"] = ["base": .stopped]
        try await world.machines.createCopy(of: "base", named: "example-vm")
        try await world.machines.addLauncher(.example())
        await world.machines.refresh()
        XCTAssertEqual(Set(world.machines.machines.map(\.ownership)), [.persistentCopy, .launcher], "a machine Tartelet manages stays listed")
    }

    func testAnEmptyGuestNameClaimsTheLaunchersOwnName() async throws {
        let world = LauncherWorld(status: "running (pid 1)")
        runningTartGuest(world, named: "example-vm")
        try await world.machines.addLauncher(.example(guestName: ""))
        await world.machines.refresh()
        XCTAssertEqual(world.machines.machines.map(\.id.name), ["example-vm"])
    }

    func testAMachineAClaimedNameCannotBeAddedByHand() async throws {
        let world = LauncherWorld(status: "running (pid 1)")
        runningTartGuest(world, named: "example-vm")
        try await world.machines.addLauncher(.example())
        await expectFailure(try await world.machines.addReference(library: qaLibrary, name: "example-vm"), "its row is the launcher's")
        XCTAssertEqual(world.store.saved.references, [])
    }

    func testAHiddenMachineIsNamedWithTheLauncherThatClaimsIt() async throws {
        let world = LauncherWorld(status: "running (pid 1)")
        runningTartGuest(world, named: "example-vm")
        try await world.machines.addLauncher(.example())
        await world.machines.refresh()
        let hidden = HiddenMachine(id: ManualMachineID(library: qaLibrary, name: "example-vm"), launcher: "example-vm")
        XCTAssertEqual(world.machines.hiddenByLauncher, [hidden], "left off the list, but never silently")
        XCTAssertTrue(hidden.note.contains("example-vm") && hidden.note.contains(qaLibrary) && hidden.note.contains("launcher VM example-vm"))
        XCTAssertTrue(hidden.note.contains("guest name"), "the note says how to list the other machine")
    }

    func testAHiddenMachineSavedEarlierIsNamedOnceNotTwice() async throws {
        let world = LauncherWorld(status: "running (pid 1)")
        runningTartGuest(world, named: "example-vm")
        await world.machines.refresh()
        try await world.machines.addLauncher(.example())
        await world.machines.refresh()
        XCTAssertEqual(world.store.saved.references.count, 1)
        XCTAssertEqual(world.machines.hiddenByLauncher.map(\.id.name), ["example-vm"], "running and saved is one machine")
        world.host.running = []
        world.host.libraries[qaLibrary] = ["example-vm": .stopped]
        await world.machines.refresh()
        XCTAssertEqual(world.machines.hiddenByLauncher.map(\.id.name), ["example-vm"], "stopped, the saved reference is still named")
    }

    func testASetGuestNameLetsAnUnrelatedMachineOfTheLaunchersNameBeListed() async throws {
        let world = LauncherWorld(status: "running (pid 1)")
        runningTartGuest(world, named: "example-vm")
        try await world.machines.addLauncher(.example(guestName: "qa-disk"))
        await world.machines.refresh()
        XCTAssertEqual(world.machines.hiddenByLauncher, [])
        XCTAssertEqual(Set(world.machines.machines.map(\.ownership)), [.launcher, .external], "each is listed once")
    }

    func testNothingIsHiddenOnceTheLauncherIsRemoved() async throws {
        let world = LauncherWorld(status: "running (pid 1)")
        runningTartGuest(world, named: "example-vm")
        try await world.machines.addLauncher(.example())
        await world.machines.refresh()
        XCTAssertEqual(world.machines.hiddenByLauncher.count, 1)
        world.machines.remove(ManualMachineID(launcher: "example-vm"))
        XCTAssertEqual(world.machines.hiddenByLauncher, [])
    }

    func testAGuestInTheSelectedLibraryIsNotReportedAsHidden() async throws {
        let world = LauncherWorld(status: "running (pid 1)")
        world.host.libraries["/Example/tart-home"] = ["example-vm": .running]
        world.host.running = [ManualMachineID(library: "/Example/tart-home", name: "example-vm")]
        try await world.machines.addLauncher(.example())
        await world.machines.refresh()
        XCTAssertEqual(world.machines.hiddenByLauncher, [], "this logic hides nothing from the selected library")
        XCTAssertEqual(world.store.saved.references, [])
    }

    func testAGuestInAScratchLibraryIsNotReportedAsHidden() async throws {
        let world = LauncherWorld(status: "running (pid 1)")
        let scratch = FileManager.default.temporaryDirectory.appending(path: "scratch-tart").path(percentEncoded: false)
        world.host.libraries[scratch] = ["example-vm": .running]
        world.host.libraries["/Example/tart-home"] = [:]
        world.host.running = [ManualMachineID(library: scratch, name: "example-vm")]
        try await world.machines.addLauncher(.example())
        await world.machines.refresh()
        XCTAssertEqual(world.machines.hiddenByLauncher, [], "discovery skips a scratch library with or without the launcher")
    }
}
