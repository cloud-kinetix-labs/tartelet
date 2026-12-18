import Foundation
import VirtualMachineDomain
import XCTest

final class SlotPlannerTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func plan(_ generation: Int = 2, pool: Int, vms: [String] = []) -> SlotPlan {
        SlotPlan(generation: generation, split: SlotSplit(pool: pool, vms: vms), updatedAt: now)
    }

    private func report(applied: Int = 2, running: Int, starting: Int = 0, age: TimeInterval = 5) -> ExternalPoolReading {
        .report(ExternalPoolReport(
            appliedGeneration: applied, macOS: .init(running: running, starting: starting, busy: running), updatedAt: now - age
        ))
    }

    private func inventory(
        qa: SlotRoleState = .stopped, pool: ExternalPoolReading, host: Int? = 1, own: Int = 0, failures: [String: SlotFailure] = [:]
    ) -> SlotInventory {
        SlotInventory(roles: [SlotRoleObservation(name: "qa-1", state: qa)], pool: pool, hostMacOSGuests: host, ownPoolSeats: own, failures: failures)
    }

    private func assess(_ plan: SlotPlan, _ inventory: SlotInventory) -> SlotAssessment {
        SlotPlanner.assess(plan, inventory, now: now)
    }

    func testAPlanTheHostMatchesIsSettled() {
        let result = assess(plan(pool: 1, vms: ["qa-1"]), inventory(qa: .running, pool: report(running: 1), host: 2))
        XCTAssertEqual(result.state, .settled)
        XCTAssertEqual(result.steps, [])
        XCTAssertEqual(result.outsidePlan, 0)
    }

    func testAStartWaitsUntilThePoolHasAppliedTheGeneration() {
        let waiting = assess(plan(pool: 1, vms: ["qa-1"]), inventory(pool: report(applied: 1, running: 1)))
        XCTAssertEqual(waiting.state, .pending)
        XCTAssertEqual(waiting.steps.map(\.action), [.waitPool, .start])
        XCTAssertEqual(waiting.steps.last?.ready, false, "a pool that has not applied the plan may still fill the seat")

        let applied = assess(plan(pool: 1, vms: ["qa-1"]), inventory(pool: report(applied: 2, running: 1)))
        XCTAssertEqual(applied.steps, [SlotStep(action: .start, vm: "qa-1", ready: true)])
    }

    func testAStartWaitsWhileAPoolGuestAboveThePlanFinishesItsJob() {
        let result = assess(plan(pool: 1, vms: ["qa-1"]), inventory(pool: report(running: 2), host: 2))
        XCTAssertEqual(result.state, .pending)
        XCTAssertEqual(result.steps.first?.action, .waitPool)
        XCTAssertTrue(result.steps.first?.detail?.contains("finishing their jobs") == true)
        XCTAssertEqual(result.steps.last, SlotStep(action: .start, vm: "qa-1", ready: false, detail: "It waits for a free seat."))
    }

    func testAMissingReportBlocksStartsAndIsNotTreatedAsStale() {
        let result = assess(plan(pool: 1, vms: ["qa-1"]), inventory(pool: .missing, host: 0))
        XCTAssertEqual(result.state, .blocked)
        XCTAssertEqual(result.blocked.map(\.code), [.poolNotReporting])
        XCTAssertEqual(result.steps.last?.ready, false, "a pool that never saw the plan may fill both seats")
    }

    func testAnUnreadableReportBlocksStarts() {
        let result = assess(plan(pool: 1, vms: ["qa-1"]), inventory(pool: .unreadable("its schema is 2"), host: 0))
        XCTAssertEqual(result.blocked.map(\.code), [.poolReportUnreadable])
        XCTAssertEqual(result.steps.last?.ready, false)
    }

    func testAStaleReportFallsBackToTheHostsOwnCountOnlyOnceThePoolHadAppliedThePlan() {
        let roomy = assess(plan(pool: 1, vms: ["qa-1"]), inventory(pool: report(applied: 2, running: 2, age: 121), host: 1))
        XCTAssertEqual(roomy.steps, [SlotStep(action: .start, vm: "qa-1", ready: true)])
        XCTAssertTrue(roomy.notes.contains { $0.contains("121 s old") })

        let neverApplied = assess(plan(pool: 1, vms: ["qa-1"]), inventory(pool: report(applied: 1, running: 1, age: 121), host: 1))
        XCTAssertEqual(neverApplied.blocked.map(\.code), [.poolNotReporting], "a pool that went quiet under the old cap may still start a guest")
        XCTAssertEqual(neverApplied.steps.last?.ready, false)

        let full = assess(plan(pool: 1, vms: ["qa-1"]), inventory(pool: report(running: 1, age: 300), host: 2))
        XCTAssertEqual(full.steps.map(\.action), [.waitPool, .start])
        XCTAssertEqual(full.steps.last?.ready, false)
    }

    func testAGuestOutsideThePlanHoldingTheSeatBlocksTheStart() {
        let result = assess(plan(pool: 1, vms: ["qa-1"]), inventory(pool: report(running: 1), host: 2))
        XCTAssertEqual(result.outsidePlan, 1)
        XCTAssertEqual(result.state, .blocked)
        XCTAssertEqual(result.blocked.map(\.code), [.seatOutsidePlan])
    }

    func testTarteletsOwnMacOSPoolCountsAgainstTheSeats() {
        let result = assess(plan(pool: 1, vms: ["qa-1"]), inventory(pool: report(running: 1), host: 2, own: 1))
        XCTAssertEqual(result.blocked.map(\.code), [.ownPoolHoldsSeats])
        XCTAssertEqual(result.steps.last?.ready, false)
    }

    func testARoleLeftOutOfThePlanIsStoppedAndARefusedStopIsRetriedNotForced() {
        let refused = SlotFailure(action: .stop, code: .stopRefused, message: "qa-1's stop was refused: busy", retryAt: now + 30)
        let early = assess(plan(pool: 2), inventory(qa: .running, pool: report(running: 1), host: 2, failures: ["qa-1": refused]))
        XCTAssertEqual(early.state, .blocked)
        XCTAssertEqual(early.blocked.map(\.code), [.stopRefused])
        XCTAssertEqual(early.steps.first?.action, .stop)
        XCTAssertEqual(early.steps.first?.ready, false)

        let later = SlotPlanner.assess(plan(pool: 2), inventory(qa: .running, pool: report(running: 1), host: 2, failures: ["qa-1": refused]), now: now + 31)
        XCTAssertEqual(later.steps.first?.ready, true)
    }

    func testUnknownHostGuestsHoldStarts() {
        let result = assess(plan(pool: 1, vms: ["qa-1"]), inventory(pool: report(running: 1), host: nil))
        XCTAssertEqual(result.blocked.map(\.code), [.hostUnreadable])
        XCTAssertNil(result.outsidePlan)
    }

    func testAPlanNamingARoleThatIsGoneIsBlocked() {
        let result = assess(plan(pool: 0, vms: ["gone"]), inventory(pool: report(running: 0), host: 0))
        XCTAssertEqual(result.blocked, [SlotBlock(code: .unknownRole, vm: "gone", message: "gone is in the plan but is no longer a role.")])
    }
}
