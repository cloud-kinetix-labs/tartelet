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
        XCTAssertEqual(admission.held, ["dev-box"])
        XCTAssertEqual(machines.machine(id)?.state, .starting)

        host.libraries[selected]?["dev-box"] = .running
        await machines.refresh()
        XCTAssertEqual(admission.held, [], "a running guest is counted by the inventory, so its reservation is released")
        XCTAssertEqual(machines.machine(id)?.state, .running)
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
            selectedLibrary: { library }, reservedNames: { [] }, shutdownTimeout: .milliseconds(20), pollInterval: .milliseconds(1)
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
            shutdownTimeout: .milliseconds(20), pollInterval: .milliseconds(1)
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

    func launch(_ id: ManualMachineID) async throws {
        if let launchFailure {
            throw FakeError(message: launchFailure)
        }
        launched.append(id)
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

final class FakeManualStore: ManualMachineStore, @unchecked Sendable {
    var saved = ManualMachineList()

    func load() throws -> ManualMachineList {
        saved
    }

    func save(_ list: ManualMachineList) throws {
        saved = list
    }
}

@MainActor
final class FakeManualAdmission: ManualMachineAdmission {
    var refusal: [CapacityHoldReason]?
    var checks = 0
    var held: [String] = []

    func admitNow(slot: String, template: String) async throws -> AdmissionClaim {
        checks += 1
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
