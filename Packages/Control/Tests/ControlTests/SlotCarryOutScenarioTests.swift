import ControlClient
import ControlData
import ControlProtocol
import Darwin
import Foundation
import VirtualMachineData
import VirtualMachineDomain
import XCTest

/// The app carrying a plan out against a simulated pool and simulated VMs, through the real command and server.
@MainActor
final class SlotCarryOutScenarioTests: XCTestCase {
    private var rig: SlotRig?
    private var loops: [Task<Void, Never>] = []

    override func tearDown() async throws {
        loops.forEach { $0.cancel() }
        loops = []
        rig?.stopServer()
        rig = nil
        try await super.tearDown()
    }

    private func started() async throws -> SlotRig {
        let rig = try await SlotRig()
        rig.startServer()
        self.rig = rig
        return rig
    }

    /// The app's own loop, every 10 ms instead of 15 s.
    @discardableResult
    private func keepTicking(_ rig: SlotRig) -> Task<Void, Never> {
        let slots = rig.world.slots
        let loop = Task { await slots.run(every: .milliseconds(10)) }
        loops.append(loop)
        return loop
    }

    /// Waits for something another task does, as long as it takes up to `timeout`, instead of guessing how long that is.
    private func waitUntil(_ what: String, timeout: Duration = .seconds(10), _ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: timeout)
        while !condition() {
            guard ContinuousClock.now < deadline else {
                return XCTFail("Gave up after \(timeout) waiting for \(what)")
            }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    private var stopsRun: Int {
        rig?.world.launcher.ran.filter { $0 == "vm-launcher --vm qa-1 down" }.count ?? 0
    }

    func testARoundTripBetweenTwoRunnersAndRunnerPlusQA() async throws {
        let rig = try await started()
        try await rig.standardSetup()

        let use = try await rig.run("slots", "use", "runner-plus-qa")
        XCTAssertEqual(use.generation, 2)
        XCTAssertEqual(use.state, "pending")
        await rig.world.slots.tick()
        XCTAssertEqual(rig.qa.status, "stopped", "nothing starts before the pool has applied the plan")

        try rig.poolApplies(running: 2)
        await rig.world.slots.tick()
        let finishing = try await rig.run("slots")
        XCTAssertEqual(rig.qa.status, "stopped", "a job above the plan is never cut short and its seat is not taken")
        let detail = (finishing.result["steps"] as? [[String: Any]])?.first?["detail"] as? String
        XCTAssertEqual(detail, "1 pool guest(s) above the plan are finishing their jobs; nothing is stopped.")

        try rig.poolApplies(running: 1)
        await rig.world.slots.tick()
        XCTAssertTrue(rig.qa.status.hasPrefix("running"))
        XCTAssertLessThanOrEqual(rig.hostMacOSGuests, 2)
        await rig.world.slots.tick()
        let settled = try await rig.run("slots")
        XCTAssertEqual(settled.state, "settled")
        XCTAssertEqual(settled.result["settledGeneration"] as? Int, 2)
        let reply1 = try await rig.run("slots", "preset", "list")
        XCTAssertEqual((reply1.result["presets"] as? [[String: Any]])?.map { $0["active"] as? Bool }, [false, true])

        let reply2 = try await rig.run("slots", "use", "two-runners")
        XCTAssertEqual(reply2.generation, 3)
        await rig.world.slots.tick()
        XCTAssertEqual(rig.qa.status, "stopped", "an idle QA VM is stopped through its own stop command")
        try rig.poolApplies(running: 2)
        await rig.world.slots.tick()
        let reply3 = try await rig.run("slots")
        XCTAssertEqual(reply3.state, "settled")
        XCTAssertEqual(rig.world.host.shutdownRequests, [], "only the role was stopped")
    }

    func testABusyQAVMKeepsTheSwitchPendingAndIsNeverForced() async throws {
        try await busyQAScenario(commandLatency: .zero, wait: 1)
    }

    func testABusyQAVMScenarioHoldsOnAMacThatAnswersSlowly() async throws {
        try await busyQAScenario(commandLatency: .milliseconds(100), wait: 2)
    }

    private func busyQAScenario(commandLatency: Duration, wait: Int) async throws {
        let rig = try await started()
        try await rig.standardSetup()
        let reply4 = try await rig.run("slots", "use", "runner-plus-qa")
        XCTAssertEqual(reply4.exit, 0)
        try rig.poolApplies(running: 1)
        await rig.world.slots.tick()
        await rig.world.slots.tick()
        let reply5 = try await rig.run("slots")
        XCTAssertEqual(reply5.state, "settled")

        rig.qa.stopExit = 10
        rig.qa.stopStops = false
        rig.qa.stopOutput = "BUSY: a session is active"
        rig.world.launcher.latency = commandLatency
        let loop = keepTicking(rig)
        let waited = try await rig.run("slots", "use", "two-runners", "--wait", "\(wait)")
        XCTAssertEqual(waited.exit, 1)
        XCTAssertEqual(waited.code, "stopRefused")
        XCTAssertTrue(waited.message.contains("BUSY: a session is active"), waited.message)
        XCTAssertTrue(rig.qa.status.hasPrefix("running"), "a refused stop is never forced")
        XCTAssertEqual(stopsRun, 1, "a refused stop waits a minute before it is retried")

        // The loop only had to run while the command waited. From here each pass is one `tick()` the test awaits, so
        // what it asserts never depends on how soon a running loop gets to its next pass on a busy Mac.
        loop.cancel()
        await loop.value
        rig.world.clock += 61
        await rig.world.slots.tick()
        XCTAssertEqual(stopsRun, 2)
        rig.qa.stopExit = 0
        rig.qa.stopStops = true
        rig.world.clock += 61
        await rig.world.slots.tick()
        XCTAssertEqual(rig.qa.status, "stopped")
        try rig.poolApplies(running: 2)
        await rig.world.slots.tick()
        let reply6 = try await rig.run("slots")
        XCTAssertEqual(reply6.state, "settled")
    }

    func testWaitThatRunsOutWhilePendingExits3NotTheAppTimeout() async throws {
        let rig = try await started()
        try await rig.standardSetup()
        let pending = try await rig.run("slots", "use", "runner-plus-qa", "--wait", "1")
        XCTAssertEqual(pending.exit, 3)
        XCTAssertEqual(pending.code, "stillPending")
        XCTAssertTrue(pending.reasons.contains { $0.hasPrefix("waitPool") }, "\(pending.reasons)")
        let reply7 = try await rig.run("slots")
        XCTAssertEqual(reply7.generation, 2, "the plan stays saved for the app to carry out")

        let silent = "\(testDirectory.path)/tt-silent-\(UUID().uuidString.prefix(8)).sock"
        let server = ControlServer(socketPath: silent, logger: SilentLogger()) { _ in
            try? await Task.sleep(for: .seconds(5))
            return Data()
        }
        XCTAssertEqual(server.start(), .listening)
        defer {
            server.stop()
            unlink(silent)
        }
        let client = ControlClient(socketPath: silent, version: .init(version: "1.0", build: "7"), timeout: .milliseconds(300))
        let unanswered = await SlotRig.blocking(client, ["slots", "use", "runner-plus-qa", "--wait", "1"])
        XCTAssertEqual(unanswered.exit, 75)
        XCTAssertTrue(unanswered.stdout.contains(#""code":"timed-out""#))
    }

    func testWaitEndsSettledOnceTheAppHasCarriedThePlanOut() async throws {
        let rig = try await started()
        try await rig.standardSetup()
        keepTicking(rig)
        loops.append(Task { [rig] in
            while !Task.isCancelled {
                try? rig.poolApplies(running: 1)
                try? await Task.sleep(for: .milliseconds(10))
            }
        })
        let waited = try await rig.run("slots", "use", "runner-plus-qa", "--wait", "5")
        XCTAssertEqual(waited.exit, 0, "\(waited.json)")
        XCTAssertEqual(waited.state, "settled")
        XCTAssertTrue(rig.qa.status.hasPrefix("running"))
    }

    func testANewerWriteReplacesAPendingOneAndAWaitSaysSo() async throws {
        let rig = try await started()
        try await rig.standardSetup()
        let waiting = Task { try await rig.run("slots", "use", "runner-plus-qa", "--wait", "5") }
        let store = FileSlotStore(directory: rig.world.slotsFolder)
        try await waitUntil("the first write to be saved as generation 2") { (try? store.loadPlan())?.generation == 2 }
        let reply8 = try await rig.run("slots", "use", "two-runners")
        XCTAssertEqual(reply8.generation, 3)
        let replaced = try await waiting.value
        XCTAssertEqual(replaced.exit, 1)
        XCTAssertEqual(replaced.code, "replaced")
        XCTAssertTrue(replaced.message.contains("Generation 2 was replaced by generation 3"), replaced.message)
    }

    func testTheReconcilerNeverStopsAGuestThatIsNotARole() async throws {
        let rig = try await started()
        let reply9 = try await rig.run("slots", "role", "add", "qa-1", "--macos")
        XCTAssertEqual(reply9.exit, 0)
        try await rig.world.manualMachines.start(ManualMachineID(library: rig.world.selectedLibrary, name: "ci-mac"))
        let reply10 = try await rig.run("slots", "set", "--pool", "0", "--vm", "qa-1")
        XCTAssertEqual(reply10.exit, 0)
        try rig.poolApplies(running: 0)
        await rig.world.slots.tick()
        XCTAssertTrue(rig.qa.status.hasPrefix("running"))

        let crowded = try await rig.run("slots", "set", "--pool", "2")
        XCTAssertEqual(crowded.code, "seatOutsidePlan", "an untagged VM holds a seat; it is refused, not stopped")
        XCTAssertEqual(crowded.exit, 1)

        let reply11 = try await rig.run("slots", "set", "--pool", "1")
        XCTAssertEqual(reply11.exit, 0)
        let reply12 = try await rig.run("slots", "role", "add", "ci-mac")
        XCTAssertEqual(reply12.code, "planPending", "tagging a running VM now would stop it")
        for _ in 0 ..< 3 {
            await rig.world.slots.tick()
        }
        try rig.poolApplies(running: 0)
        await rig.world.slots.tick()
        XCTAssertEqual(rig.qa.status, "stopped", "the role left out of the plan is stopped")
        XCTAssertEqual(rig.world.host.shutdownRequests, [], "the untagged copy and the other library's guest are never asked to stop")
        XCTAssertEqual(rig.world.host.libraries[rig.world.selectedLibrary]?["ci-mac"], .running)
        XCTAssertEqual(rig.world.host.libraries[SlotRig.lab]?["lab-2"], .running)
        let status = try await rig.run("slots")
        XCTAssertEqual(status.state, "settled")
        XCTAssertEqual((status.result["actual"] as? [String: Any])?["outsidePlan"] as? Int, 1)
    }

    func testAStaleReportFallsBackToTheHostCountAndAnUnknownSchemaHoldsStarts() async throws {
        let rig = try await started()
        try await rig.standardSetup()
        let reply13 = try await rig.run("slots", "use", "runner-plus-qa")
        XCTAssertEqual(reply13.exit, 0)
        try rig.report(applied: 2, running: 2, age: 300)
        rig.poolRunning = 1
        let stale = try await rig.run("slots")
        XCTAssertEqual((stale.result["actual"] as? [String: Any])?["poolReport"] as? String, "stale")
        await rig.world.slots.tick()
        XCTAssertTrue(rig.qa.status.hasPrefix("running"), "a pool that stopped reporting starts nothing, so the host's count decides")

        let reply14 = try await rig.run("slots", "use", "two-runners")
        XCTAssertEqual(reply14.exit, 0)
        await rig.world.slots.tick()
        XCTAssertEqual(rig.qa.status, "stopped")
        let reply15 = try await rig.run("slots", "use", "runner-plus-qa")
        XCTAssertEqual(reply15.exit, 0)
        try Data(#"{"schema":2,"appliedGeneration":9}"#.utf8).write(to: rig.world.slotsFolder.appending(path: FileSlotStore.reportFile))
        await rig.world.slots.tick()
        let unreadable = try await rig.run("slots")
        XCTAssertEqual(unreadable.state, "blocked")
        XCTAssertEqual((unreadable.result["blocked"] as? [[String: Any]])?.first?["code"] as? String, "poolReportUnreadable")
        XCTAssertEqual(rig.qa.status, "stopped", "an unknown report schema starts nothing")
    }

    func testCancelMakesWhatRunsNowThePlanAndIsANoOpOnceSettled() async throws {
        let rig = try await started()
        try await rig.standardSetup()
        let reply16 = try await rig.run("slots", "use", "runner-plus-qa")
        XCTAssertEqual(reply16.generation, 2)
        let cancelled = try await rig.run("slots", "cancel")
        XCTAssertEqual(cancelled.generation, 3)
        XCTAssertEqual(cancelled.plan?["pool"] as? Int, 2)
        XCTAssertEqual(cancelled.plan?["vms"] as? [String], [])
        try rig.poolApplies(running: 2)
        await rig.world.slots.tick()
        XCTAssertEqual(rig.qa.status, "stopped")
        let reply17 = try await rig.run("slots")
        XCTAssertEqual(reply17.state, "settled")
        let reply18 = try await rig.run("slots", "cancel")
        XCTAssertEqual(reply18.generation, 3, "nothing is pending, so nothing is written")
    }
}
