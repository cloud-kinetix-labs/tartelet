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

    // A launcher's status line may name its own process, as in `running (pid 40)`. That is a fact about the VM, not a
    // guess from a name: the guest started under that process is the VM's, whatever it is called.
    private func startedUnder(_ processes: [Int32], pid: Int, name: String? = "Example Desk", memory: UInt64 = 16 << 30) -> RunningGuest {
        RunningGuest(
            vmDirectory: "process \(pid)", spec: GuestSpec(os: .other, cpuCount: 8, memoryBytes: memory),
            displayName: name, ancestorProcessIDs: processes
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

    func testALauncherRunningItsOwnGuestNeedsNoNote() async throws {
        let world = LauncherWorld(status: "running (pid 1)")
        runningTartGuest(world, named: "example-vm")
        try await world.machines.addLauncher(.example())
        await world.machines.refresh()
        XCTAssertEqual(world.machines.machines.map(\.id.name), ["example-vm"], "its guest is its row")
        XCTAssertEqual(world.machines.hiddenByLauncher.map(\.id.name), ["example-vm"], "still left off the list")
        XCTAssertEqual(world.machines.hiddenByLauncher.compactMap(\.note), [], "but nothing is worth saying in the normal case")
    }

    func testAMachineThatRunsWhileItsLauncherIsStoppedIsNamedWithTheLauncher() async throws {
        let world = LauncherWorld(status: "stopped")
        runningTartGuest(world, named: "example-vm")
        try await world.machines.addLauncher(.example())
        await world.machines.refresh()
        let hidden = HiddenMachine(
            id: ManualMachineID(library: qaLibrary, name: "example-vm"), launcher: "example-vm",
            doubt: .launcherNotRunning(launcherState: "stopped")
        )
        XCTAssertEqual(world.machines.hiddenByLauncher, [hidden])
        let note = try XCTUnwrap(hidden.note)
        XCTAssertTrue(note.contains("example-vm") && note.contains(qaLibrary) && note.contains("reports stopped"), note)
        XCTAssertTrue(note.contains("guest name"), "the note says how to list the other machine")
    }

    func testALauncherWhoseStatusCannotBeReadIsNotTakenToRunTheMachine() async throws {
        let world = LauncherWorld(status: "running (pid 1)")
        world.vm.statusExit = 1
        runningTartGuest(world, named: "example-vm")
        try await world.machines.addLauncher(.example())
        await world.machines.refresh()
        XCTAssertEqual(world.machines.hiddenByLauncher.first?.doubt, .launcherNotRunning(launcherState: "an unreadable state"))
    }

    func testASavedMachineInAnotherLibraryThanTheLaunchersGuestIsNamed() async throws {
        let world = LauncherWorld(status: "running (pid 1)")
        let other = "/Volumes/Other/tart-home"
        world.host.libraries[other] = ["example-vm": .running]
        world.host.libraries["/Example/tart-home"] = [:]
        world.host.running = [ManualMachineID(library: other, name: "example-vm")]
        await world.machines.refresh()
        XCTAssertEqual(world.store.saved.references.count, 1, "found while no launcher claimed the name")
        world.host.libraries[other] = ["example-vm": .stopped]
        runningTartGuest(world, named: "example-vm")
        try await world.machines.addLauncher(.example())
        await world.machines.refresh()
        let byLibrary = Dictionary(uniqueKeysWithValues: world.machines.hiddenByLauncher.map { ($0.id.library, $0) })
        XCTAssertNil(try XCTUnwrap(byLibrary[qaLibrary], "the launcher's own guest is listed as hidden").doubt)
        XCTAssertEqual(byLibrary[other]?.doubt, .otherLibrary(ownLibrary: qaLibrary))
        let note = try XCTUnwrap(byLibrary[other]?.note)
        XCTAssertTrue(note.contains(other) && note.contains("Its own guest runs in \(qaLibrary)"), note)
    }

    func testAHiddenMachineSavedEarlierIsNamedOnceNotTwice() async throws {
        let world = LauncherWorld(status: "running (pid 1)")
        runningTartGuest(world, named: "example-vm")
        await world.machines.refresh()
        try await world.machines.addLauncher(.example())
        await world.machines.refresh()
        XCTAssertEqual(world.store.saved.references.count, 1)
        XCTAssertEqual(world.machines.hiddenByLauncher.map(\.id.name), ["example-vm"], "running and saved is one machine")
        XCTAssertEqual(world.machines.hiddenByLauncher.compactMap(\.note), [], "and it is the launcher's own guest")
        world.host.running = []
        world.host.libraries[qaLibrary] = ["example-vm": .stopped]
        await world.machines.refresh()
        XCTAssertEqual(world.machines.hiddenByLauncher.map(\.id.name), ["example-vm"], "stopped, the saved reference is still named")
        XCTAssertEqual(world.machines.hiddenByLauncher.first?.doubt, .otherLibrary(ownLibrary: nil), "with no running guest to compare, it is in doubt")
    }

    func testADeclaredGuestNameIsNeverInDoubtWhileTheLauncherRuns() async throws {
        let world = LauncherWorld(status: "running (pid 1)")
        let other = "/Volumes/Other/tart-home"
        world.host.libraries[other] = ["qa-disk": .running]
        world.host.libraries["/Example/tart-home"] = [:]
        world.host.running = [ManualMachineID(library: other, name: "qa-disk")]
        await world.machines.refresh()
        XCTAssertEqual(world.store.saved.references.count, 1, "saved while no launcher claimed it")
        world.host.libraries[other] = ["qa-disk": .stopped]
        runningTartGuest(world, named: "qa-disk")
        try await world.machines.addLauncher(.example(guestName: "qa-disk"))
        await world.machines.refresh()
        let byLibrary = Dictionary(uniqueKeysWithValues: world.machines.hiddenByLauncher.map { ($0.id.library, $0) })
        XCTAssertNil(try XCTUnwrap(byLibrary[other], "the saved machine is left off the list").doubt, "the operator named the guest: deliberate")
        XCTAssertNil(try XCTUnwrap(byLibrary[qaLibrary]).doubt)
    }

    func testAStoppedLauncherWithItsOwnStoppedSavedMachineIsNotNamedForever() async throws {
        let world = LauncherWorld(status: "stopped")
        runningTartGuest(world, named: "example-vm")
        await world.machines.refresh()
        world.host.running = []
        world.host.libraries[qaLibrary] = ["example-vm": .stopped]
        try await world.machines.addLauncher(.example())
        await world.machines.refresh()
        XCTAssertEqual(world.machines.hiddenByLauncher.map(\.id.name), ["example-vm"], "left off the list")
        XCTAssertEqual(world.machines.hiddenByLauncher.compactMap(\.note), [], "nothing runs, so there is nothing to doubt")
    }

    func testTwoSpellingsOfOneLibraryAreNotTwoLibraries() async throws {
        let world = LauncherWorld(status: "running (pid 1)")
        let alias = "/Volumes/Lab-alias/tart-home"
        world.host.libraryIdentities = [qaLibrary: "same", alias: "same"]
        world.host.libraries[alias] = ["example-vm": .stopped]
        world.host.libraries[qaLibrary] = ["example-vm": .running]
        world.host.libraries["/Example/tart-home"] = [:]
        world.host.running = [ManualMachineID(library: alias, name: "example-vm")]
        await world.machines.refresh()
        world.host.running = [ManualMachineID(library: qaLibrary, name: "example-vm")]
        try await world.machines.addLauncher(.example())
        await world.machines.refresh()
        XCTAssertEqual(world.machines.hiddenByLauncher.map(\.id.library).count, 2, "the guest and its saved alias are both left off")
        XCTAssertEqual(world.machines.hiddenByLauncher.compactMap(\.note), [], "one folder under two spellings is one library")
    }

    func testTheDoubtRulesAsAPureFunction() {
        let own = ManualMachineID(library: "/a", name: "vm")
        let elsewhere = ManualMachineID(library: "/b", name: "vm")
        let launcher = LauncherMachine.example("vm")
        func find(
            _ state: ManualMachineState, guests: [ManualMachineID] = [own], refs: [ManualMachineID] = [], running: Bool = false,
            l: LauncherMachine = launcher, same: @escaping (String, String) -> Bool = { $0 == $1 }
        ) -> [HiddenMachine.Doubt?] {
            HiddenMachine.find(
                runningGuests: guests, references: refs.map { (id: $0, isRunning: running) }, launchers: [l], states: [l.id: state],
                isSameLibrary: same
            ).map(\.doubt)
        }
        XCTAssertEqual(find(.running), [nil], "the normal case")
        XCTAssertEqual(find(.starting), [nil])
        XCTAssertEqual(find(.stopping), [nil])
        XCTAssertEqual(find(.stopped), [.launcherNotRunning(launcherState: "stopped")])
        XCTAssertEqual(find(.running, guests: [own, elsewhere]), [.otherLibrary(ownLibrary: nil), .otherLibrary(ownLibrary: nil)], "two guests of the name: neither is known to be its own")
        XCTAssertEqual(find(.running, refs: [elsewhere]), [nil, .otherLibrary(ownLibrary: "/a")])
        XCTAssertEqual(find(.running, refs: [elsewhere], l: .example("vm", guestName: "vm")), [nil, nil], "a declared guest name is deliberate")
        XCTAssertEqual(find(.running, guests: []), [], "nothing hidden, nothing to say")
        XCTAssertEqual(find(.stopped, guests: [], refs: [own], running: true), [.launcherNotRunning(launcherState: "stopped")], "a saved machine that runs counts")
        XCTAssertEqual(find(.stopped, guests: [], refs: [own]), [nil], "a stopped launcher and a stopped saved machine: nothing to doubt")
        XCTAssertEqual(
            find(.running, guests: [own], refs: [ManualMachineID(library: "/a-alias", name: "vm")], same: { $0.hasPrefix("/a") && $1.hasPrefix("/a") }),
            [nil, nil], "two spellings of one folder are one library"
        )
        let sibling = LauncherMachine.example("sibling", guestName: "vm")
        let both = HiddenMachine.find(
            runningGuests: [own], references: [], launchers: [sibling, launcher],
            states: [sibling.id: .stopped, launcher.id: .running]
        )
        XCTAssertEqual(both.map(\.launcher), ["vm"], "the launcher that runs settles a name two launchers claim")
        XCTAssertEqual(both.map(\.doubt), [nil])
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
