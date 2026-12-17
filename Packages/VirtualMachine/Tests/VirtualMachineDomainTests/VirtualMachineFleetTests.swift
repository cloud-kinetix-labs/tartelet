import Foundation
import VirtualMachineDomain
import XCTest

@MainActor
final class VirtualMachineFleetTests: XCTestCase {
    func testEveryJobGetsAFreshCloneThatIsDeletedAfterSuccessOrFailure() async throws {
        let base = FakeFleetVirtualMachine(outcomes: [.succeed, .fail])
        let fleet = makeFleet(base: base)
        base.onStart = { run in
            if run == 2 {
                fleet.stop()
            }
        }

        fleet.start(numberOfMachines: 1)
        try await waitUntilStopped(fleet)

        XCTAssertEqual(base.events, [
            "clone base-1", "start base-1 #1", "delete base-1",
            "clone base-1", "start base-1 #2", "delete base-1"
        ])
    }

    func testDrainLetsTheRunningJobFinishWithoutReplacement() async throws {
        let base = FakeFleetVirtualMachine(outcomes: [.waitForRelease])
        let fleet = makeFleet(base: base)

        fleet.start(numberOfMachines: 1)
        try await base.waitUntilRunning()
        fleet.stop()
        XCTAssertTrue(fleet.isStarted)
        base.release()
        try await waitUntilStopped(fleet)

        XCTAssertEqual(base.events, ["clone base-1", "start base-1 #1", "delete base-1"])
    }

    func testFailedStartsDeleteTheCloneAndBackOff() async throws {
        let base = FakeFleetVirtualMachine(outcomes: [.fail, .fail, .fail, .fail])
        let sleeper = RecordingSleeper()
        let fleet = makeFleet(base: base, sleeper: sleeper)
        sleeper.onSleep = { count in
            if count == 4 {
                fleet.stopImmediately()
            }
        }

        fleet.start(numberOfMachines: 1)
        try await waitUntilStopped(fleet)

        XCTAssertEqual(base.events.filter { $0.hasPrefix("delete") }.count, 4)
        XCTAssertEqual(base.events.filter { $0.hasPrefix("clone") }.count, 4)
        XCTAssertEqual(sleeper.delays, [.seconds(5), .seconds(10), .seconds(20), .seconds(40)])
    }

    func testBackOffIsCappedAndResetsAfterASuccessfulJob() async throws {
        let base = FakeFleetVirtualMachine(outcomes: Array(repeating: .fail, count: 8) + [.succeed, .fail])
        let sleeper = RecordingSleeper()
        let fleet = makeFleet(base: base, sleeper: sleeper)
        sleeper.onSleep = { count in
            if count == 9 {
                fleet.stopImmediately()
            }
        }

        fleet.start(numberOfMachines: 1)
        try await waitUntilStopped(fleet)

        XCTAssertEqual(sleeper.delays, [5, 10, 20, 40, 80, 160, 300, 300, 5].map { .seconds($0) })
    }

    func testFailedCloneIsRetriedWithBackOff() async throws {
        let base = FakeFleetVirtualMachine(outcomes: [])
        base.cloneError = URLError(.cannotCreateFile)
        let sleeper = RecordingSleeper()
        let fleet = makeFleet(base: base, sleeper: sleeper)
        sleeper.onSleep = { count in
            if count == 2 {
                fleet.stopImmediately()
            }
        }

        fleet.start(numberOfMachines: 1)
        try await waitUntilStopped(fleet)

        XCTAssertEqual(sleeper.delays, [.seconds(5), .seconds(10)])
        XCTAssertFalse(base.events.contains { $0.hasPrefix("start") })
    }

    func testDrainAfterAFailureStopsWithoutRetrying() async throws {
        let base = FakeFleetVirtualMachine(outcomes: [.fail])
        let sleeper = RecordingSleeper()
        let fleet = makeFleet(base: base, sleeper: sleeper)
        base.onStart = { _ in
            fleet.stop()
        }

        fleet.start(numberOfMachines: 1)
        try await waitUntilStopped(fleet)

        XCTAssertEqual(base.events, ["clone base-1", "start base-1 #1", "delete base-1"])
        XCTAssertTrue(sleeper.delays.isEmpty)
    }

    func testImmediateStopDeletesTheRunningClone() async throws {
        let base = FakeFleetVirtualMachine(outcomes: [.waitForRelease])
        let fleet = makeFleet(base: base)

        fleet.start(numberOfMachines: 1)
        try await base.waitUntilRunning()
        fleet.stopImmediately()
        try await base.waitForEvent("delete base-1")

        XCTAssertEqual(base.events.filter { $0 == "delete base-1" }.count, 1)
        XCTAssertFalse(fleet.isStarted)
    }
}

private extension VirtualMachineFleetTests {
    func makeFleet(
        base: FakeFleetVirtualMachine,
        sleeper: RecordingSleeper = RecordingSleeper()
    ) -> VirtualMachineFleet {
        VirtualMachineFleet(logger: FakeLogger(), admission: AlwaysAdmit(), baseVirtualMachine: base) { delay in
            await sleeper.sleep(for: delay)
        }
    }

    func waitUntilStopped(_ fleet: VirtualMachineFleet) async throws {
        try await waitUntil("the fleet stopped") { !fleet.isStarted }
    }
}

func waitUntil(_ description: String, condition: () -> Bool) async throws {
    let deadline = Date().addingTimeInterval(10)
    while !condition() {
        guard Date() < deadline else {
            XCTFail("Timed out waiting until \(description)")
            throw CancellationError()
        }
        try await Task.sleep(for: .milliseconds(10))
    }
}

final class AlwaysAdmit: VirtualMachineStartAdmission {
    func admit(
        slot: String,
        template: String,
        onHold: @escaping @Sendable ([CapacityHoldReason]) -> Void
    ) async throws -> AdmissionClaim {
        AdmissionClaim(slot: slot)
    }

    func release(_ claim: AdmissionClaim) async {}
}

final class RecordingSleeper {
    var onSleep: (Int) -> Void = { _ in }
    private let lock = NSLock()
    private var storedDelays: [Duration] = []

    var delays: [Duration] {
        lock.withLock { storedDelays }
    }

    func sleep(for delay: Duration) async {
        let count = lock.withLock {
            storedDelays.append(delay)
            return storedDelays.count
        }
        onSleep(count)
    }
}

final class FakeFleetVirtualMachine: VirtualMachine {
    enum Outcome {
        case succeed
        case fail
        case waitForRelease
    }

    let name: String
    let canStart = true
    var onStart: (Int) -> Void = { _ in }
    var cloneError: Error?

    private let lock = NSLock()
    private var outcomes: [Outcome]
    private var storedEvents: [String] = []
    private var runCount = 0
    private var isRunning = false
    private var isReleased = false
    private unowned let base: FakeFleetVirtualMachine?

    var events: [String] {
        lock.withLock { storedEvents }
    }

    init(outcomes: [Outcome]) {
        name = "base"
        self.outcomes = outcomes
        base = nil
    }

    private init(name: String, base: FakeFleetVirtualMachine) {
        self.name = name
        self.outcomes = []
        self.base = base
    }

    func start() async throws {
        let root = base ?? self
        let (run, outcome) = root.lock.withLock {
            root.runCount += 1
            root.storedEvents.append("start \(name) #\(root.runCount)")
            let outcome = root.outcomes.isEmpty ? Outcome.fail : root.outcomes.removeFirst()
            return (root.runCount, outcome)
        }
        root.onStart(run)
        switch outcome {
        case .succeed:
            return
        case .fail:
            throw URLError(.cannotConnectToHost)
        case .waitForRelease:
            root.lock.withLock { root.isRunning = true }
            while !root.lock.withLock({ root.isReleased }) {
                try await Task.sleep(for: .milliseconds(10))
            }
        }
    }

    func clone(named newName: String) async throws -> VirtualMachine {
        let root = base ?? self
        if let cloneError = root.cloneError {
            throw cloneError
        }
        root.lock.withLock { root.storedEvents.append("clone \(newName)") }
        return FakeFleetVirtualMachine(name: newName, base: root)
    }

    func delete() async throws {
        let root = base ?? self
        root.lock.withLock { root.storedEvents.append("delete \(name)") }
    }

    func getIPAddress() async throws -> String {
        "192.0.2.1"
    }

    func waitUntilRunning() async throws {
        try await waitUntil("the job is running") { lock.withLock { isRunning } }
    }

    func waitForEvent(_ event: String) async throws {
        try await waitUntil(event) { events.contains(event) }
    }

    func release() {
        lock.withLock { isReleased = true }
    }
}
