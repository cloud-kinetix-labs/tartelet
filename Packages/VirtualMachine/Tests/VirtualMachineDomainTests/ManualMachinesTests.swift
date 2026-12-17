@testable import VirtualMachineDomain
import XCTest

@MainActor
final class ManualMachinesTests: XCTestCase {
    private let selected = "/Users/runner/.tart"
    private let qa = "/Volumes/QA/tart-home"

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

    func testAnotherSpellingOfTheSelectedLibraryIsTheSameLibrary() async throws {
        let real = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString).path(percentEncoded: false)
        let alias = real + "-alias"
        try FileManager.default.createDirectory(atPath: real, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: alias, withDestinationPath: real)
        defer {
            try? FileManager.default.removeItem(atPath: alias)
            try? FileManager.default.removeItem(atPath: real)
        }
        let host = FakeManualHost()
        host.libraries[ManualMachineID.standardized(real)] = ["base-1": .running, "desk": .stopped]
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
            selectedLibrary: { library }, reservedNames: { [] }, shutdownTimeout: .milliseconds(20), startTimeout: .milliseconds(20), pollInterval: .milliseconds(1)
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
        XCTAssertEqual(host.deleted, [])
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
}

private extension ManualMachinesTests {
    func makeMachines(
        host: FakeManualHost,
        store: FakeManualStore? = nil,
        admission: FakeManualAdmission? = nil,
        reserved: Set<String> = []
    ) -> ManualMachines {
        ManualMachines(
            host: host, store: store ?? FakeManualStore(), admission: admission ?? FakeManualAdmission(),
            selectedLibrary: { [selected] in selected }, reservedNames: { reserved },
            shutdownTimeout: .milliseconds(20), startTimeout: .milliseconds(20), pollInterval: .milliseconds(1)
        )
    }

    func assertThrows(_ expression: @autoclosure () async throws -> some Any, _ message: String = "", line: UInt = #line) async {
        do {
            _ = try await expression()
            XCTFail("Expected an error \(message)", line: line)
        } catch {}
    }
}

extension ManualMachines {
    func addCopyForTesting(_ name: String) async throws {
        try await adopt(ManualMachineReference(id: ManualMachineID(library: selectedLibrary(), name: name), ownership: .persistentCopy))
    }
}

@MainActor
final class FakeManualHost: ManualMachineHost {
    var libraries: [String: [String: TartMachineState]] = [:]
    var running: [ManualMachineID] = []
    var otherGuests: [RunningGuest] = []
    var launched: [ManualMachineID] = []
    var broughtForward: [ManualMachineID] = []
    var shutdownRequests: [ManualMachineID] = []
    var clones: [ManualMachineID] = []
    var deleted: [ManualMachineID] = []
    var launchFailure: String?
    var shutdownFailure: String?
    var stopOnShutdown = false
    /// What the launched `tart run` does: reach running, exit at once with a status, or stay alive without running.
    var launchBehavior = LaunchBehavior.runs
    var lastLaunch: FakeLaunch?

    enum LaunchBehavior {
        case runs
        case exits(Int32)
        case hangs
    }

    func machines(inLibrary library: String) async throws -> [String: TartMachineState] {
        guard let machines = libraries[library] else {
            throw ManualMachineError.libraryUnavailable(library)
        }
        return machines
    }

    func spec(of id: ManualMachineID) async throws -> GuestSpec {
        .qaMac
    }

    func runningGuests() async -> (tart: [ManualMachineID], other: [RunningGuest]) {
        (running, otherGuests)
    }

    func clone(_ source: String, as id: ManualMachineID) async throws {
        clones.append(id)
        libraries[id.library]?[id.name] = .stopped
    }

    func launch(_ id: ManualMachineID) async throws -> ManualLaunch {
        if let launchFailure {
            throw FakeError(message: launchFailure)
        }
        launched.append(id)
        let launch = FakeLaunch()
        lastLaunch = launch
        switch launchBehavior {
        case .runs:
            libraries[id.library]?[id.name] = .running
        case let .exits(status):
            launch.exitStatus = status
        case .hangs:
            break
        }
        return launch
    }

    func requestShutdown(_ id: ManualMachineID, os: GuestOS?) async throws {
        if let shutdownFailure {
            throw FakeError(message: shutdownFailure)
        }
        shutdownRequests.append(id)
        if stopOnShutdown {
            libraries[id.library]?[id.name] = .stopped
        }
    }

    func bringForward(_ id: ManualMachineID) async throws {
        broughtForward.append(id)
    }
}

final class FakeLaunch: ManualLaunch, @unchecked Sendable {
    var exitStatus: Int32?
}

final class FakeManualStore: ManualMachineStore, @unchecked Sendable {
    var saved = ManualMachineList()
    var loadFailure: String?
    var saves = 0

    func load() throws -> ManualMachineList {
        if let loadFailure {
            throw FakeError(message: loadFailure)
        }
        return saved
    }

    func save(_ list: ManualMachineList) throws {
        saves += 1
        saved = list
    }
}

@MainActor
final class FakeManualAdmission: ManualMachineAdmission {
    var refusal: [CapacityHoldReason]?
    var checks = 0
    var held: [String] = []
    var delay: Duration?

    func admitNow(slot: String, template: String) async throws -> AdmissionClaim {
        checks += 1
        if let delay {
            try await Task.sleep(for: delay)
        }
        if let refusal {
            throw CapacityRefusal(reasons: refusal)
        }
        held.append(slot)
        return AdmissionClaim(slot: slot)
    }

    func release(_ claim: AdmissionClaim) async {
        held.removeAll { $0 == claim.slot }
    }
}
