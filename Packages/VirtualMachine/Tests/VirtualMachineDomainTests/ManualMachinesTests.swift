@testable import VirtualMachineDomain
import VirtualMachineTestSupport
import XCTest

private let selected = ManualLibrary.selected
private let qa = ManualLibrary.qa

@MainActor
final class ManualMachinesTests: XCTestCase {
    func testRunnerTemplatesMatchMetadataEvenWhenNamesSuggestTheOtherPool() async throws {
        let host = FakeManualHost()
        host.specs = ["mac-base": .linux, "linux-base": .qaMac, "copy": .qaMac]
        let machines = makeMachines(host: host)
        try await machines.addCopyForTesting("copy")

        let templates = await machines.runnerTemplates(named: ["mac-base", "copy", "linux-base"])
        XCTAssertEqual(templates.names(for: .macOS), ["linux-base"])
        XCTAssertEqual(templates.names(for: .linux), ["mac-base"])
        XCTAssertEqual(templates.unreadableOSCount, 0)
    }

    func testUnreadableTemplateDoesNotHideOtherMachines() async {
        let host = FakeManualHost()
        host.unreadableSpecs = [ManualMachineID(library: selected, name: "broken")]
        let templates = await makeMachines(host: host).runnerTemplates(named: ["broken", "working"])
        XCTAssertEqual(templates.names(for: .macOS), ["working"])
        XCTAssertEqual(templates.names(for: .linux), [])
        XCTAssertEqual(templates.unreadableOSCount, 1)
    }

    func testRunnerTemplatesExcludeUnknownGuestsFromBothPools() async {
        let host = FakeManualHost()
        host.specs["mac-base"] = GuestSpec(os: .other, cpuCount: 2, memoryBytes: 4 << 30)
        host.unreadableSpecs = [ManualMachineID(library: selected, name: "broken")]
        let templates = await makeMachines(host: host).runnerTemplates(named: ["mac-base", "broken"])
        XCTAssertEqual(templates.names(for: .macOS), [])
        XCTAssertEqual(templates.names(for: .linux), [])
        XCTAssertEqual(templates.unreadableOSCount, 2)
    }

    func testRunningGuestsInAnotherLibraryAppearOnceAcrossRefreshesAndRestarts() async throws {
        let host = FakeManualHost()
        host.libraries[qa] = ["qa-1": .running, "qa-2": .running]
        host.running = [.init(library: qa, name: "qa-1"), .init(library: qa, name: "qa-2")]
        let store = FakeManualStore()
        let machines = makeMachines(host: host, store: store)
        await machines.refresh()
        await machines.refresh()
        XCTAssertEqual(machines.machines.map(\.id.name), ["qa-1", "qa-2"])
        XCTAssertEqual(machines.machines.map(\.ownership), [.external, .external])
        XCTAssertEqual(machines.machines.first?.spec, .qaMac)
        XCTAssertEqual(machines.machines.first?.state, .running)

        let relaunched = makeMachines(host: host, store: store)
        await relaunched.refresh()
        XCTAssertEqual(relaunched.machines.map(\.id), machines.machines.map(\.id))
    }

    func testSameNameInTwoLibrariesStaysTwoMachines() async throws {
        let host = FakeManualHost()
        host.libraries[qa] = ["desk": .stopped]
        host.libraries["/Volumes/Other/tart-home"] = ["desk": .running]
        let machines = makeMachines(host: host)
        try await machines.addReference(library: qa, name: "desk")
        try await machines.addReference(library: "/Volumes/Other/tart-home/", name: "desk")
        try await machines.addReference(library: qa, name: "desk")
        XCTAssertEqual(machines.machines.map(\.id.library), ["/Volumes/Other/tart-home", qa])
        XCTAssertEqual(machines.machines.map(\.state), [.running, .stopped])
    }

    func testOfflineLibraryKeepsItsMachinesAsUnavailable() async throws {
        let host = FakeManualHost()
        host.libraries[qa] = ["qa-1": .running]
        host.running = [.init(library: qa, name: "qa-1")]
        let machines = makeMachines(host: host)
        await machines.refresh()
        host.libraries[qa] = nil
        host.running = []
        await machines.refresh()
        XCTAssertEqual(machines.machines.map(\.id.name), ["qa-1"])
        XCTAssertEqual(machines.machines.first?.state, .libraryUnavailable)
        XCTAssertNotNil(machines.machines.first?.unavailableReason(.open))
    }

    func testRunnerClonesInTheSelectedLibraryAreNeverDiscovered() async throws {
        let host = FakeManualHost()
        host.libraries[selected] = ["template-1": .running]
        host.running = [.init(library: selected, name: "template-1")]
        let machines = makeMachines(host: host)
        await machines.refresh()
        XCTAssertEqual(machines.machines, [])
    }

    func testExternalMachinesAreNeverStartedOrStoppedButCanBeBroughtForward() async throws {
        let host = FakeManualHost()
        host.libraries[qa] = ["qa-1": .running, "qa-2": .stopped]
        let machines = makeMachines(host: host)
        try await machines.addReference(library: qa, name: "qa-1")
        try await machines.addReference(library: qa, name: "qa-2")
        let running = ManualMachineID(library: qa, name: "qa-1")
        let stopped = ManualMachineID(library: qa, name: "qa-2")
        try await machines.open(running)
        XCTAssertEqual(host.broughtForward, [running])
        await assertThrows(try await machines.open(stopped))
        await assertThrows(try await machines.start(stopped))
        await assertThrows(try await machines.requestShutdown(running))
        XCTAssertEqual(host.launched, [])
        XCTAssertEqual(host.shutdownRequests, [])
        XCTAssertNotNil(machines.machine(stopped)?.unavailableReason(.start))
    }

    func testPersistentCopyIsValidatedAndLeavesTheSourceUnchanged() async throws {
        let host = FakeManualHost()
        host.libraries[selected] = ["ubuntu": .stopped, "template": .stopped, "busy": .running]
        let machines = makeMachines(host: host, reserved: ["template"])
        for bad in ["", "-x", "a/b", "..", "ubuntu", "template", "template-3", String(repeating: "a", count: 65)] {
            await assertThrows(try await machines.createCopy(of: "ubuntu", named: bad), bad)
        }
        await assertThrows(try await machines.createCopy(of: "busy", named: "copy"), "a running source is not copied")
        try await machines.createCopy(of: "ubuntu", named: "dev-box")
        XCTAssertEqual(host.clones.map(\.name), ["dev-box"])
        XCTAssertEqual(host.libraries[selected]?["ubuntu"], .stopped)
        let copy = try XCTUnwrap(machines.machine(ManualMachineID(library: selected, name: "dev-box")))
        XCTAssertEqual(copy.ownership, .persistentCopy)
        XCTAssertEqual(copy.state, .stopped)
        XCTAssertEqual(host.launched, [])
    }

    func testAGuestStartedHereStaysOutOfRunnerHistoryAfterItsReferenceIsRemoved() async throws {
        let host = FakeManualHost()
        host.libraries[selected] = ["dev-box": .stopped]
        let machines = makeMachines(host: host)
        try await machines.addCopyForTesting("dev-box")
        let id = ManualMachineID(library: selected, name: "dev-box")
        try await machines.start(id)
        machines.remove(id)
        await machines.refresh()
        XCTAssertEqual(machines.directories, [id.directory])
        XCTAssertTrue(machines.protectedNamesInSelectedLibrary.contains("dev-box"))
        host.libraries[selected]?["dev-box"] = .stopped
        await machines.refresh()
        XCTAssertEqual(machines.directories, [])
    }

    func testAnUnreadableListIsNeverOverwritten() async throws {
        let host = FakeManualHost()
        host.libraries[qa] = ["qa-1": .running]
        host.running = [.init(library: qa, name: "qa-1")]
        let store = FakeManualStore()
        store.loadFailure = "corrupt"
        let machines = makeMachines(host: host, store: store)
        await machines.refresh()
        XCTAssertNotNil(machines.storeProblem)
        XCTAssertEqual(machines.machines.map(\.id.name), ["qa-1"], "discovered guests are still shown")
        XCTAssertEqual(store.saves, 0)
        await assertThrows(try await machines.addReference(library: qa, name: "qa-1"))
        machines.remove(ManualMachineID(library: qa, name: "qa-1"))
        XCTAssertEqual(store.saves, 0)
    }

    func testRunnerClonesAndCopiesAreNotTemplatesAndManualNamesAreProtected() async throws {
        let host = FakeManualHost()
        host.libraries[selected] = ["base": .stopped, "base-2": .stopped, "base-1": .stopped, "desk": .stopped]
        let machines = makeMachines(host: host, reserved: ["base"])
        await assertThrows(try await machines.createCopy(of: "base-2", named: "copy"), "a stopped runner clone")
        try await machines.addCopyForTesting("desk")
        await assertThrows(try await machines.createCopy(of: "desk", named: "copy"), "a persistent copy")
        let sources = await machines.copySources()
        XCTAssertEqual(sources, ["base"])
        XCTAssertTrue(machines.protectedNamesInSelectedLibrary.contains("desk"))
    }

    // The host answers what the file system says; the domain never calls stat itself, so nothing here exists on disk.
    func testAnotherSpellingOfTheSelectedLibraryIsTheSameLibraryAsTheHostReportsIt() async throws {
        let real = "/Volumes/Example/tart-home"
        let alias = "/Users/runner/link-to-tart-home"
        let host = FakeManualHost()
        host.libraryIdentities = [real: "16777234:42", alias: "16777234:42"]
        host.libraries[real] = ["base-1": .running, "desk": .stopped]
        host.running = [ManualMachineID(library: real, name: "base-1")]
        let machines = ManualMachines(
            host: host, store: FakeManualStore(), admission: FakeManualAdmission(),
            selectedLibrary: { alias }, reservedNames: { ["base"] }, pollInterval: .milliseconds(1)
        )
        await machines.refresh()
        XCTAssertEqual(machines.machines, [], "a runner clone seen through another path is not discovered")
        try await machines.adopt(ManualMachineReference(id: ManualMachineID(library: real, name: "desk"), ownership: .external))
        XCTAssertEqual(machines.protectedNamesInSelectedLibrary, ["desk"])
        XCTAssertEqual(machines.machines.first?.isInSelectedLibrary, true)
    }

    func testAnotherLibraryIsAnotherLibraryOnceItsIdentityIsKnown() async throws {
        let host = FakeManualHost()
        host.libraryIdentities = [selected: "1:1", qa: "1:2"]
        host.libraries[qa] = ["qa-1": .running]
        host.running = [ManualMachineID(library: qa, name: "qa-1")]
        let machines = makeMachines(host: host)
        await machines.refresh()
        XCTAssertEqual(machines.machines.map(\.id.name), ["qa-1"])
        XCTAssertEqual(machines.machines.first?.isInSelectedLibrary, false)
        XCTAssertEqual(machines.protectedNamesInSelectedLibrary, [], "a different library protects nothing in this one")
    }

    // A pool deletes its clones by name, so not knowing where a manual VM lives must protect its name.
    func testALibraryWhoseIdentityIsUnknownProtectsItsNamesFromRunnerClones() async throws {
        let host = FakeManualHost()
        host.libraries[qa] = ["desk": .stopped]
        host.unreadableLibraries = [qa]
        let machines = makeMachines(host: host)
        try await machines.addReference(library: qa, name: "desk")
        XCTAssertEqual(machines.protectedNamesInSelectedLibrary, ["desk"])
        XCTAssertEqual(machines.machines.first?.isInSelectedLibrary, false, "it is not offered to start under another library's capacity checks")
    }

    func testAskingWhichNamesAreProtectedReadsNoIdentity() async throws {
        let host = FakeManualHost()
        host.libraryIdentities = [selected: "1:1", qa: "1:2"]
        host.libraries[qa] = ["desk": .stopped]
        let machines = makeMachines(host: host)
        try await machines.addReference(library: qa, name: "desk")
        let reads = host.identityReads
        _ = machines.protectedNamesInSelectedLibrary
        _ = machines.copyNamesInSelectedLibrary
        XCTAssertEqual(host.identityReads, reads, "the synchronous properties the window and the pools call read a cache")
    }

    func testRemovingAReferenceKeepsTheMachineAndADiscoveredOneStaysRemoved() async throws {
        let host = FakeManualHost()
        host.libraries[qa] = ["qa-1": .running]
        host.libraries[selected] = ["dev-box": .stopped]
        host.running = [.init(library: qa, name: "qa-1")]
        let store = FakeManualStore()
        let machines = makeMachines(host: host, store: store)
        await machines.refresh()
        try await machines.addCopyForTesting("dev-box")
        machines.remove(ManualMachineID(library: qa, name: "qa-1"))
        machines.remove(ManualMachineID(library: selected, name: "dev-box"))
        await machines.refresh()
        XCTAssertEqual(machines.machines, [])
        XCTAssertEqual(host.libraries[selected]?["dev-box"], .stopped)
        let relaunched = makeMachines(host: host, store: store)
        await relaunched.refresh()
        XCTAssertEqual(relaunched.machines, [])

        try await relaunched.addReference(library: qa, name: "qa-1")
        XCTAssertEqual(relaunched.machines.map(\.id.name), ["qa-1"])
    }

    func testExternalGuestsOutsideTartAreListedReadOnly() async throws {
        let host = FakeManualHost()
        host.otherGuests = [RunningGuest(vmDirectory: "process 42", spec: GuestSpec(os: .other, cpuCount: 6, memoryBytes: 8 * .gib), displayName: "Desktop")]
        let machines = makeMachines(host: host)
        await machines.refresh()
        XCTAssertEqual(machines.otherGuests.map(\.displayName), ["Desktop"])
    }

    func testCopiesInTheSelectedLibraryAreNamedForHistoryExclusion() async throws {
        let host = FakeManualHost()
        host.libraries[selected] = ["dev-box": .stopped]
        host.libraries[qa] = ["qa-1": .running]
        let machines = makeMachines(host: host)
        try await machines.addCopyForTesting("dev-box")
        try await machines.addReference(library: qa, name: "qa-1")
        XCTAssertEqual(machines.directories, [selected + "/vms/dev-box", qa + "/vms/qa-1"])
    }

    func testAGuestRunningFromATemporaryLibraryIsNeverDiscoveredButCanBeAddedByHand() async throws {
        let temporary = FileManager.default.temporaryDirectory.appending(path: "scratch-\(UUID().uuidString)/home").path(percentEncoded: false)
        let host = FakeManualHost()
        host.libraries[temporary] = ["desk": .running]
        host.libraries["/tmp/scratch/home"] = ["desk": .running]
        host.running = [.init(library: temporary, name: "desk"), .init(library: "/private" + temporary, name: "desk"), .init(library: "/tmp/scratch/home", name: "desk")]
        let store = FakeManualStore()
        let machines = makeMachines(host: host, store: store)
        await machines.refresh()
        XCTAssertEqual(machines.machines, [])
        XCTAssertEqual(store.saved.references, [], "nothing is saved for a guest that goes with its folder")

        try await machines.addReference(library: temporary, name: "desk")
        XCTAssertEqual(machines.machines.map(\.id.name), ["desk"])
    }

    func testAMachineTartNoLongerListsIsDroppedAndNotDismissed() async throws {
        let host = FakeManualHost()
        host.libraries[qa] = ["qa-1": .stopped, "qa-2": .stopped]
        let store = FakeManualStore()
        let machines = makeMachines(host: host, store: store)
        try await machines.addReference(library: qa, name: "qa-1")
        try await machines.addReference(library: qa, name: "qa-2")
        host.libraries[qa]?["qa-1"] = nil
        await machines.refresh()
        XCTAssertEqual(machines.machines.map(\.id.name), ["qa-2"])
        XCTAssertEqual(store.saved.references.map(\.id.name), ["qa-2"])
        XCTAssertEqual(store.saved.dismissed, [], "a machine that comes back is still discovered")
    }

    func testOneFlakyTartListDoesNotDropARowAndTheNextReadHealsIt() async throws {
        let host = FakeManualHost()
        host.libraries[selected] = ["dev-box": .stopped]
        let store = FakeManualStore()
        let machines = makeMachines(host: host, store: store)
        try await machines.addCopyForTesting("dev-box")
        let id = ManualMachineID(library: selected, name: "dev-box")

        host.omittedFromList = [id]
        await machines.refresh()
        XCTAssertEqual(machines.machine(id)?.state, .missing, "the list left it out but its folder is still on disk")
        XCTAssertEqual(store.saved.references.map(\.id), [id], "one flaky list never drops a saved row")

        host.omittedFromList = []
        await machines.refresh()
        XCTAssertEqual(machines.machine(id)?.state, .stopped)
        XCTAssertEqual(store.saved.references.map(\.id), [id])
    }

    func testALibraryTheFileSystemSaysIsDeletedIsDroppedButAnOfflineOneIsKept() async throws {
        let deleted = "/Users/runner/scratch-home"
        let host = FakeManualHost()
        host.libraries[deleted] = ["desk": .stopped]
        host.libraries[qa] = ["qa-1": .stopped]
        let store = FakeManualStore()
        let machines = makeMachines(host: host, store: store)
        try await machines.addReference(library: deleted, name: "desk")
        try await machines.addReference(library: qa, name: "qa-1")
        host.libraries[deleted] = nil
        host.libraries[qa] = nil
        host.deletedLibraries = [deleted]
        await machines.refresh()
        XCTAssertEqual(machines.machines.map(\.id.library), [qa])
        XCTAssertEqual(machines.machines.first?.state, .libraryUnavailable)
        XCTAssertEqual(store.saved.references.map(\.id.library), [qa])
    }

    func testAMachineBeingStartedIsNotDroppedWhileTartDoesNotListItYet() async throws {
        let host = FakeManualHost()
        host.libraries[selected] = ["dev-box": .stopped]
        host.launchBehavior = .hangs
        let store = FakeManualStore()
        let machines = makeMachines(host: host, store: store)
        try await machines.addCopyForTesting("dev-box")
        let id = ManualMachineID(library: selected, name: "dev-box")
        await assertThrows(try await machines.start(id), "the launch never reaches running")
        host.libraries[selected]?["dev-box"] = nil
        await machines.refresh()
        XCTAssertEqual(machines.machines.map(\.id), [id], "its reservation is still held until Tart reports it or the process exits")
    }
}
