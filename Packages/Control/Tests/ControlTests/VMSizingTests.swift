import ControlProtocol
import XCTest

/// The starting split of a Mac between dev and CI: with no history, with history, on an over-committed host and beside
/// two macOS guests that already run.
final class VMSizingTests: XCTestCase {
    private typealias Fixtures = VMSizingFixtures

    private func recommend(
        host: VMSizing.Host = Fixtures.quietHost, guests: [VMSizing.Guest] = [], machines: [VMLayout.Machine] = [],
        pools: [VMLayout.System: VMSizing.Pool] = Fixtures.pools(), history: VMSizing.History? = nil,
        options: VMSizing.Options = VMSizing.Options()
    ) -> VMSizing.Proposal {
        VMSizing.recommend(VMSizing.Input(host: host, guests: guests, machines: machines, pools: pools, history: history, options: options))
    }

    private func role(_ proposal: VMSizing.Proposal, _ name: String, _ system: String) -> VMSizing.RolePlan? {
        proposal.roles.first { $0.role == name && $0.system == system }
    }

    private func pool(_ proposal: VMSizing.Proposal, _ name: String) -> VMSizing.PoolPlan? {
        proposal.pools.first { $0.pool == name }
    }

    private func assertWithinBudget(_ proposal: VMSizing.Proposal, file: StaticString = #filePath, line: UInt = #line) {
        let budget = proposal.budget
        XCTAssertLessThanOrEqual(
            Fixtures.proposedGuestMemoryGiB(proposal) + budget.fixedMemoryGiB, budget.memoryCeilingGiB, "memory", file: file, line: line
        )
        XCTAssertLessThanOrEqual(Fixtures.proposedGuestVCPUs(proposal), budget.vcpus, "vCPUs", file: file, line: line)
    }

    // MARK: Queue arithmetic

    func testAJobArrivingAtOneBusyGuestWaitsWithTheShareOfTimeItIsBusy() {
        XCTAssertEqual(VMSizing.waitProbability(servers: 1, offeredLoad: 0.5), 0.5, accuracy: 1e-9)
        XCTAssertEqual(VMSizing.waitProbability(servers: 2, offeredLoad: 1), 1.0 / 3.0, accuracy: 1e-9)
        XCTAssertEqual(VMSizing.waitProbability(servers: 2, offeredLoad: 2), 1, "a load the guests cannot carry always waits")
    }

    func testMoreArrivalsOrLongerJobsNeedAtLeastAsManyGuests() {
        let few = VMSizing.serversNeeded(arrivalsPerHour: 6, meanJobSeconds: 300, targetSeconds: 120)
        let many = VMSizing.serversNeeded(arrivalsPerHour: 30, meanJobSeconds: 300, targetSeconds: 120)
        let long = VMSizing.serversNeeded(arrivalsPerHour: 30, meanJobSeconds: 900, targetSeconds: 120)
        XCTAssertGreaterThanOrEqual(few, 1)
        XCTAssertGreaterThan(many, few)
        XCTAssertGreaterThanOrEqual(long, many)
        XCTAssertEqual(VMSizing.serversNeeded(arrivalsPerHour: 0, meanJobSeconds: 300, targetSeconds: 120), 1)
    }

    func testATighterQueueTargetNeedsAtLeastAsManyGuests() {
        let loose = VMSizing.serversNeeded(arrivalsPerHour: 20, meanJobSeconds: 600, targetSeconds: 600)
        let tight = VMSizing.serversNeeded(arrivalsPerHour: 20, meanJobSeconds: 600, targetSeconds: 30)
        XCTAssertGreaterThanOrEqual(tight, loose)
    }

    // MARK: No history

    func testWithNoHistoryTheProposalSaysSoAndExplainsEachDefaultItUses() {
        let proposal = recommend()
        XCTAssertEqual(proposal.basis, "defaults")
        XCTAssertTrue(proposal.figures.isEmpty, "no history, so no measured figure")
        XCTAssertEqual(proposal.targetQueueP90Seconds, 120)
        let names = Set(proposal.defaults.map(\.name))
        for name in ["memoryComfortShare", "devShareCap", "devFloor", "guestSize.macOS", "macOSCount", "targetQueueP90"] {
            XCTAssertTrue(names.contains(name), "\(name) is a default this proposal used: \(names.sorted())")
        }
        XCTAssertTrue(proposal.defaults.allSatisfy { !$0.value.isEmpty && !$0.reason.isEmpty }, "every default carries a value and a reason")
        XCTAssertTrue(proposal.notes.contains { $0.contains("no job history") }, "\(proposal.notes)")
        XCTAssertFalse(names.contains("shedShare"), "the host is not under pressure, so shedding is not a default in play")
    }

    func testAQuietMacKeepsGuestMemoryBelowTheComfortShareAndTheHostReserve() {
        let proposal = recommend()
        XCTAssertEqual(proposal.budget.memoryCeilingGiB, 89, "70% of 128 GiB is lower than 128 GiB minus the 12 GiB reserve")
        XCTAssertEqual(proposal.budget.vcpus, 12, "16 cores less the 4-core reserve, at an overcommit of 1")
        XCTAssertFalse(proposal.host.overCommitted)
        assertWithinBudget(proposal)
    }

    func testWithNoDevVMBothMacOSSeatsGoToCIAndDevRunsOnLinux() throws {
        let proposal = recommend()
        XCTAssertEqual(proposal.seats.devSystem, "lnx")
        XCTAssertEqual(proposal.seats.ciNight, 2)
        XCTAssertEqual(proposal.seats.ciDay, 2, "a Linux dev VM takes no macOS seat")
        let ci = try XCTUnwrap(role(proposal, "ci", "mac"))
        XCTAssertEqual(ci.count, 2)
        XCTAssertEqual(proposal.presets.map(\.name), ["ci"], "dev takes no seat, so day and night are the same split")
        XCTAssertEqual(proposal.presets.first?.pool, 2)
        XCTAssertEqual(proposal.presets.first?.vms, [])
        let dev = try XCTUnwrap(role(proposal, "dev", "lnx"))
        XCTAssertEqual(dev.count, 1)
        XCTAssertGreaterThanOrEqual(dev.vcpus, 4, "dev gets what CI leaves, and the floor is 4 vCPUs when the budget has them")
        XCTAssertGreaterThanOrEqual(dev.memoryGiB, 16)
    }

    func testCIIsSizedFirstAndDevTakesWhatIsLeftUpToItsCap() throws {
        let proposal = recommend()
        let dev = try XCTUnwrap(role(proposal, "dev", "lnx"))
        XCTAssertLessThanOrEqual(Double(dev.vcpus), 0.35 * Double(proposal.budget.vcpus) + 1)
        XCTAssertLessThanOrEqual(dev.memoryGiB, Int(0.35 * Double(proposal.budget.memoryGiB)) + 1)
        let mac = try XCTUnwrap(pool(proposal, "macOS"))
        XCTAssertEqual(mac.count, 2)
        XCTAssertEqual(mac.basis, "defaults")
    }

    func testWithoutALinuxTemplateThereAreNoLinuxGuestsAndTheProposalSaysWhy() throws {
        let proposal = recommend()
        let linux = try XCTUnwrap(pool(proposal, "linux"))
        XCTAssertTrue(linux.count == 0) // swiftlint:disable:this empty_count
        XCTAssertNil(role(proposal, "ci", "lnx"))
        XCTAssertTrue(proposal.notes.contains { $0.contains("Linux") && $0.contains("template") }, "\(proposal.notes)")
    }

    func testALinuxTemplateGetsWhatCPULeavesAfterMacOSCIAndDev() throws {
        let proposal = recommend(pools: Fixtures.pools(macOSTemplate: true, linuxTemplate: true))
        assertWithinBudget(proposal)
        let linux = try XCTUnwrap(pool(proposal, "linux"))
        XCTAssertLessThanOrEqual(linux.count, VMSizing.linuxCountWithoutHistory)
        XCTAssertEqual(try XCTUnwrap(pool(proposal, "macOS")).count, 2, "macOS CI is sized before Linux CI")
        // swiftlint:disable:next empty_count
        XCTAssertTrue(proposal.defaults.contains { $0.name == "linuxCountCap" } || linux.count == 0)
    }

    func testASmallMacGetsTheSmallDevFloorAndTheProposalStatesIt() throws {
        let small = VMSizing.Host(cpus: 8, memoryBytes: 32 << 30)
        let proposal = recommend(host: small, pools: Fixtures.pools(macOSTemplate: true))
        assertWithinBudget(proposal)
        let floor = try XCTUnwrap(proposal.defaults.first { $0.name == "devFloor" })
        XCTAssertEqual(floor.value, "2 vCPUs, 8 GiB", "the floor the proposal used, not the larger one the table lists")
        let dev = try XCTUnwrap(role(proposal, "dev", "lnx"))
        XCTAssertGreaterThanOrEqual(dev.vcpus, 2)
        XCTAssertGreaterThanOrEqual(dev.memoryGiB, 8)
    }

    func testACPUShortageShrinksTheGuestsCPUAndLeavesItsMemoryAlone() throws {
        let proposal = recommend(pools: Fixtures.pools(macOSTemplate: true, linuxTemplate: true))
        let mac = try XCTUnwrap(pool(proposal, "macOS"))
        XCTAssertLessThan(mac.vcpus, 4, "12 vCPUs cannot hold dev, two macOS guests and a Linux one at the template's size")
        XCTAssertEqual(mac.memoryGiB, 8, "memory is not short, so the template's 8 GiB stays")
    }

    func testRaisingCPUOvercommitGivesLinuxCIRoomAndTheNoteSaysItsPrice() throws {
        let tight = recommend(pools: Fixtures.pools(macOSTemplate: true, linuxTemplate: true))
        var host = Fixtures.quietHost
        host.cpuOvercommit = 2
        let roomy = recommend(host: host, pools: Fixtures.pools(macOSTemplate: true, linuxTemplate: true))
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(pool(roomy, "linux")).count, try XCTUnwrap(pool(tight, "linux")).count)
        XCTAssertEqual(roomy.budget.vcpus, 28)
        XCTAssertTrue(tight.notes.contains { $0.contains("cpuOvercommit") }, "CPU binds on this Mac, so the note names the lever: \(tight.notes)")
    }

    // MARK: With history

    func testWithHistoryTheProposalUsesTheMeasuredFiguresAndNamesThem() throws {
        let proposal = recommend(pools: Fixtures.pools(macOS: 2, linux: 1, macOSTemplate: true, linuxTemplate: true), history: Fixtures.busyHistory)
        XCTAssertEqual(proposal.basis, "history")
        let figures = Dictionary(uniqueKeysWithValues: proposal.figures.map { ($0.name, $0.value) })
        XCTAssertNotNil(figures["macOS jobs"])
        XCTAssertNotNil(figures["macOS queue wait p90"])
        XCTAssertNotNil(figures["macOS mean job time"])
        XCTAssertNotNil(figures["macOS peak arrivals per hour"])
        XCTAssertNotNil(figures["host idle share"])
        XCTAssertEqual(try XCTUnwrap(pool(proposal, "macOS")).basis, "history")
        XCTAssertFalse(proposal.defaults.contains { $0.name == "guestSize.macOS" }, "the size came from the jobs, not from a default")
    }

    func testAMacOSQueueLongerThanTheTargetIsCappedByTheTwoSeatsAndSaysSo() throws {
        let proposal = recommend(pools: Fixtures.pools(macOS: 2, linux: 1, macOSTemplate: true, linuxTemplate: true), history: Fixtures.busyHistory)
        XCTAssertEqual(try XCTUnwrap(pool(proposal, "macOS")).count, 2)
        XCTAssertTrue(proposal.notes.contains { $0.contains("macOS") && $0.contains("seat") && $0.contains("Linux") }, "\(proposal.notes)")
        assertWithinBudget(proposal)
    }

    func testALinuxQueueNeedsMoreGuestsThanOneWhenArrivalsOutrunOne() throws {
        var host = Fixtures.quietHost
        host.cpuOvercommit = 2
        let proposal = recommend(
            host: host, pools: Fixtures.pools(macOS: 2, linux: 1, macOSTemplate: true, linuxTemplate: true), history: Fixtures.busyHistory
        )
        let linux = try XCTUnwrap(pool(proposal, "linux"))
        let needed = VMSizing.serversNeeded(arrivalsPerHour: 10, meanJobSeconds: 300, targetSeconds: 120)
        XCTAssertGreaterThanOrEqual(needed, 2)
        XCTAssertEqual(linux.count, needed, "as many as the model needs when the budget has the room")
        XCTAssertEqual(linux.basis, "history")
    }

    func testATighterTargetNeverProposesFewerGuests() throws {
        let pools = Fixtures.pools(macOS: 2, linux: 1, macOSTemplate: true, linuxTemplate: true)
        var host = Fixtures.quietHost
        host.cpuOvercommit = 3
        let loose = recommend(host: host, pools: pools, history: Fixtures.busyHistory, options: VMSizing.Options(targetQueueP90Seconds: 600))
        let tight = recommend(host: host, pools: pools, history: Fixtures.busyHistory, options: VMSizing.Options(targetQueueP90Seconds: 30))
        XCTAssertEqual(tight.targetQueueP90Seconds, 30)
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(pool(tight, "linux")).count, try XCTUnwrap(pool(loose, "linux")).count)
    }

    func testAnIdleMacWithShortQueuesLetsDevTakeMoreThanTheDefaultCap() throws {
        let defaults = recommend(pools: Fixtures.pools(macOS: 2, macOSTemplate: true))
        let idle = recommend(pools: Fixtures.pools(macOS: 2, macOSTemplate: true), history: Fixtures.idleHistory)
        let before = try XCTUnwrap(role(defaults, "dev", "lnx"))
        let after = try XCTUnwrap(role(idle, "dev", "lnx"))
        XCTAssertGreaterThanOrEqual(after.memoryGiB, before.memoryGiB)
        XCTAssertGreaterThanOrEqual(after.vcpus, before.vcpus)
        XCTAssertTrue(idle.defaults.contains { $0.name == "devShareCap" && $0.value.contains("50") }, "\(idle.defaults)")
    }

    func testAPoolWithTooFewJobsKeepsItsDefaultsAndTheNoteSaysHowFewThereWere() throws {
        let thin = VMSizing.History(
            windowDays: 3, pools: [.mac: VMSizing.PoolHistory(jobs: 7, queueWaitP90Seconds: 500, meanDurationSeconds: 600, peakArrivalsPerHour: 5)]
        )
        let proposal = recommend(pools: Fixtures.pools(macOS: 2, macOSTemplate: true), history: thin)
        XCTAssertEqual(proposal.basis, "defaults", "7 jobs is under the 20 a pool needs")
        XCTAssertEqual(try XCTUnwrap(pool(proposal, "macOS")).basis, "defaults")
        XCTAssertTrue(proposal.notes.contains { $0.contains("7") && $0.contains("20") }, "\(proposal.notes)")
    }

    // MARK: Over-committed host

    func testAnOverCommittedHostIsSaidSoAndOnlyEverShedsGuestMemory() throws {
        let proposal = recommend(host: Fixtures.overCommittedHost, guests: Fixtures.overCommittedGuests)
        XCTAssertTrue(proposal.host.overCommitted)
        XCTAssertEqual(proposal.host.guestMemoryGiB, 74)
        XCTAssertEqual(proposal.host.guestVCPUs, 18)
        XCTAssertEqual(proposal.host.memoryPressure, "warning")
        XCTAssertEqual(proposal.host.swapUsedGiB, 37)
        XCTAssertTrue(proposal.host.reasons.contains { $0.contains("warning") }, "\(proposal.host.reasons)")
        XCTAssertTrue(proposal.host.reasons.contains { $0.contains("swap") }, "\(proposal.host.reasons)")
        XCTAssertEqual(proposal.budget.memoryCeilingGiB, 62, "85% of the 74 GiB running now, not 70% of the 128 GiB")
        XCTAssertLessThan(Fixtures.proposedGuestMemoryGiB(proposal), 74, "pressure is already at warning: nothing grows")
        XCTAssertLessThanOrEqual(Fixtures.proposedGuestVCPUs(proposal), 12)
        assertWithinBudget(proposal)
        XCTAssertTrue(proposal.defaults.contains { $0.name == "shedShare" })
        XCTAssertTrue(proposal.notes.contains { $0.contains("over-committed") && $0.contains("shed") }, "\(proposal.notes)")
    }

    func testSwapAboveTheAllowanceCountsAsPressureEvenWhenMacOSReportsNormal() {
        var host = Fixtures.quietHost
        host.swapUsedBytes = 20 << 30
        let proposal = recommend(host: host, guests: [VMSizing.Guest(name: "dev-lnx-01", guest: .linux, size: Fixtures.size(4, 40))])
        XCTAssertTrue(proposal.host.overCommitted)
        XCTAssertEqual(proposal.budget.memoryCeilingGiB, 34, "85% of the 40 GiB running now")
    }

    func testAnotherToolsGuestKeepsItsResourcesWhateverIsProposed() throws {
        let foreign = VMSizing.Guest(name: "qemu-box", guest: .other, size: Fixtures.size(4, 16), foreign: true)
        let proposal = recommend(guests: [foreign])
        XCTAssertEqual(proposal.budget.fixedVCPUs, 4)
        XCTAssertEqual(proposal.budget.fixedMemoryGiB, 16)
        XCTAssertLessThanOrEqual(Fixtures.proposedGuestVCPUs(proposal), 8)
        assertWithinBudget(proposal)
    }

    // MARK: Two macOS guests already run

    func testBesideTwoRunningMacOSGuestsTheDayPresetNeverAsksForMoreThanTwoSeats() throws {
        let guests = [
            VMSizing.Guest(name: "dev-mac-01", guest: .darwin, size: Fixtures.size(4, 16)),
            VMSizing.Guest(name: "ci-mac-01-1", guest: .darwin, size: Fixtures.size(4, 8), managed: true)
        ]
        let machines = [
            VMLayout.Machine(name: "dev-mac-01", guest: .darwin, use: .manualVM),
            VMLayout.Machine(name: "ci-mac-01", guest: .darwin, use: .poolTemplate)
        ]
        let proposal = recommend(guests: guests, machines: machines, pools: Fixtures.pools(macOS: 2, macOSTemplate: true))
        XCTAssertEqual(proposal.host.macOSGuests, 2)
        XCTAssertEqual(proposal.seats.devSystem, "mac")
        XCTAssertEqual(proposal.seats.ciDay, 1)
        XCTAssertEqual(proposal.seats.ciNight, 2)
        let day = try XCTUnwrap(proposal.presets.first { $0.name == "day" })
        let night = try XCTUnwrap(proposal.presets.first { $0.name == "night" })
        XCTAssertEqual(day.pool, 1)
        XCTAssertEqual(day.vms, ["dev-mac-01"])
        XCTAssertEqual(night.pool, 2)
        XCTAssertEqual(night.vms, [])
        for preset in proposal.presets {
            XCTAssertLessThanOrEqual(preset.pool + preset.vms.count, 2, "\(preset.name) keeps within Apple's two macOS guests")
        }
        XCTAssertTrue(proposal.notes.contains { $0.contains("two macOS guests") && $0.contains("running") }, "\(proposal.notes)")
        XCTAssertEqual(role(proposal, "dev", "mac")?.existing, ["dev-mac-01"])
    }
}
