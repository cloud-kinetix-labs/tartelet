import ControlProtocol
import XCTest

/// Nothing is proposed below a floor, a guest outside Tartelet's library is never a role, and the host keeps what its own stages need.
final class VMSizingFloorTests: XCTestCase {
    private func size(_ vcpus: Int, _ gib: UInt64) -> VMSizing.Size {
        VMSizing.Size(vcpus: vcpus, memoryBytes: gib << 30)
    }

    /// A Mac under memory pressure whose guests, all outside this proposal, already hold more than the memory ceiling.
    private var crowded: VMSizing.Input {
        let guests = [
            VMSizing.Guest(name: "scratch-vm", guest: .darwin, size: size(6, 12), foreign: true),
            VMSizing.Guest(name: "lab-1", guest: .darwin, size: size(6, 16), foreign: true),
            VMSizing.Guest(name: "box-1", guest: .other, size: size(8, 16), foreign: true),
            VMSizing.Guest(name: "box-2", guest: .other, size: size(8, 32), foreign: true),
            VMSizing.Guest(name: "tools", guest: .linux, size: size(4, 6), foreign: true),
            VMSizing.Guest(name: "small-1", guest: .other, size: size(2, 2), foreign: true),
            VMSizing.Guest(name: "small-2", guest: .other, size: size(2, 2), foreign: true)
        ]
        let host = VMSizing.Host(cpus: 16, memoryBytes: 128 << 30, pressure: .warning, swapUsedBytes: 47 << 30, cpuOvercommit: 3)
        return VMSizing.Input(
            host: host, guests: guests,
            machines: [VMLayout.Machine(name: "box-1", guest: .other, use: .manualVM, isProtected: true, isRunning: true, isLauncher: true)],
            pools: [
                .mac: VMSizing.Pool(configured: 1, maximum: 2, template: "ci-mac-01", templateSize: size(4, 6)),
                .lnx: VMSizing.Pool(configured: 2, maximum: 16, template: "ci-lnx-01", templateSize: size(2, 4))
            ]
        )
    }

    func testWhenMemoryIsTheLimitNoVMIsProposedBelowAFloorAndTheShortfallIsSaid() throws {
        let proposal = VMSizing.recommend(crowded)
        let short = try XCTUnwrap(proposal.shortfall, "the guests outside this proposal hold 86 GiB of a 73 GiB ceiling")
        XCTAssertEqual(short.resource, "memory")
        XCTAssertEqual(short.unit, "GiB")
        XCTAssertGreaterThan(short.toFree, 0)
        XCTAssertEqual(short.needed - short.available, short.toFree)
        XCTAssertTrue(short.why.contains("below a floor"), short.why)
        for role in proposal.roles where role.count != 0 { // swiftlint:disable:this empty_count
            XCTAssertGreaterThan(role.memoryGiB, 0, "\(role.role) is proposed at 0 GiB: \(role)")
        }
        XCTAssertEqual(proposal.roles.first { $0.role == "dev" }?.count, 0, "a dev VM with no memory is not a proposal")
        XCTAssertTrue(proposal.roles.allSatisfy { $0.role == "dev" || $0.count == 0 }) // swiftlint:disable:this empty_count
        XCTAssertTrue(proposal.commands.isEmpty, "nothing applies until memory is freed: \(proposal.commands)")
    }

    func testTheShortfallNamesMemoryNotCPUAndNeverASuggestedProtectedVM() throws {
        let proposal = VMSizing.recommend(crowded)
        XCTAssertFalse(proposal.notes.contains { $0.contains("CPU is the binding limit") }, "\(proposal.notes)")
        XCTAssertTrue(proposal.notes.contains { $0.contains("Memory is the limit") }, "\(proposal.notes)")
        let short = try XCTUnwrap(proposal.shortfall)
        XCTAssertFalse(short.stop.contains { $0.name == "box-1" }, "box-1 is a protected VM: \(short.stop)")
        XCTAssertGreaterThanOrEqual(short.stop.reduce(0) { $0 + $1.amount }, short.toFree, "the guests named free enough")
    }

    func testAGuestOutsideTheManagedLibraryIsCountedForSeatsButNeverARole() {
        let guests = [VMSizing.Guest(name: "scratch-vm", guest: .darwin, size: size(6, 12), foreign: true)]
        let input = VMSizing.Input(
            host: VMSizing.Host(cpus: 16, memoryBytes: 128 << 30), guests: guests,
            pools: [.mac: VMSizing.Pool(configured: 1, maximum: 2, template: "ci-mac-01", templateSize: size(4, 8))]
        )
        let proposal = VMSizing.recommend(input)
        let dev = proposal.roles.first { $0.role == "dev" }
        XCTAssertEqual(dev?.existing, [], "it is not the dev VM: \(String(describing: dev))")
        XCTAssertEqual(dev?.system, "lnx", "dev defaults to Linux, which takes no macOS seat")
        XCTAssertEqual(proposal.host.macOSGuests, 1, "it still runs a macOS guest")
        let ci = proposal.roles.first { $0.role == "ci" && $0.system == "mac" }
        XCTAssertEqual(ci?.count, 1, "it holds one of the two seats, so CI gets one")
        XCTAssertFalse(proposal.commands.contains { $0.command.contains("scratch-vm") }, "\(proposal.commands)")
        XCTAssertFalse(proposal.presets.contains { $0.vms.contains("scratch-vm") })
    }

    func testTheHostKeepsCPUAndMemoryFreeForTheStagesItRuns() throws {
        let host = VMSizing.Host(cpus: 16, memoryBytes: 128 << 30)
        let pools: [VMLayout.System: VMSizing.Pool] = [
            .mac: VMSizing.Pool(configured: 0, maximum: 2, template: "ci-mac-01", templateSize: size(4, 8))
        ]
        let plain = VMSizing.recommend(VMSizing.Input(host: host, pools: pools))
        let needs = VMLayout.needs(traits: [.hypervisor], host: VMLayout.HostPlace(name: "this-mac", cpus: 16, memoryBytes: 128 << 30))
        let kept = try XCTUnwrap(needs.reserve)
        let reserved = VMSizing.recommend(VMSizing.Input(host: host, pools: pools, options: VMSizing.Options(hostNeeds: needs)))

        XCTAssertNil(plain.hostStages)
        XCTAssertEqual(reserved.hostStages, needs)
        XCTAssertEqual(reserved.budget.hostVCPUs, kept.cpus)
        XCTAssertEqual(reserved.budget.hostMemoryGiB, kept.memoryGiB)
        XCTAssertEqual(plain.budget.hostVCPUs, 0)
        XCTAssertEqual(reserved.budget.vcpus, plain.budget.vcpus - kept.cpus, "taken off before any guest")
        XCTAssertLessThanOrEqual(
            VMSizingFixtures.proposedGuestMemoryGiB(reserved) + kept.memoryGiB, Int(reserved.budget.memoryCeilingGiB),
            "the guests and the host's own stage fit under the ceiling together"
        )
        XCTAssertTrue(reserved.notes.contains { $0.contains("The host keeps") }, "\(reserved.notes)")
        XCTAssertLessThan(
            VMSizingFixtures.proposedGuestMemoryGiB(reserved), VMSizingFixtures.proposedGuestMemoryGiB(plain) + 1,
            "guests never get more because the host keeps some back"
        )
    }

    func testEveryRowSaysWhereItRuns() {
        let proposal = VMSizing.recommend(VMSizing.Input(
            host: VMSizing.Host(cpus: 16, memoryBytes: 128 << 30),
            pools: [.mac: VMSizing.Pool(configured: 0, maximum: 2, template: "ci-mac-01", templateSize: size(4, 8))]
        ))
        XCTAssertEqual(proposal.host.where, "host")
        XCTAssertTrue(proposal.roles.allSatisfy { $0.where == "vm" })
        XCTAssertTrue(proposal.pools.allSatisfy { $0.where == "vm" })
    }

    private func quietInput(machines: [VMLayout.Machine] = [], guests: [VMSizing.Guest] = [], history: VMSizing.History? = nil, configuredMac: Int = 0) -> VMSizing.Input {
        VMSizing.Input(
            host: VMSizing.Host(cpus: 16, memoryBytes: 128 << 30), guests: guests, machines: machines,
            pools: [
                .mac: VMSizing.Pool(configured: configuredMac, maximum: 2, template: "ci-mac-01", templateSize: size(4, 8)),
                .lnx: VMSizing.Pool(configured: 0, maximum: 6)
            ],
            history: history
        )
    }

    func testARunningProtectedRunVMIsFixedCapacityAndNeverTheDevVM() throws {
        let machines = [VMLayout.Machine(name: "run-mac-01", guest: .darwin, use: .manualVM, isProtected: true, isRunning: true)]
        let guests = [VMSizing.Guest(name: "run-mac-01", guest: .darwin, size: size(4, 16))]
        let proposal = VMSizing.recommend(quietInput(machines: machines, guests: guests))
        let dev = try XCTUnwrap(proposal.roles.first { $0.role == "dev" })
        XCTAssertEqual(dev.system, "lnx", "a run VM is not the dev VM, so dev keeps its default and takes no macOS seat")
        XCTAssertEqual(dev.existing, [])
        XCTAssertEqual(proposal.budget.fixedMemoryGiB, 16, "its memory is fixed capacity")
        XCTAssertEqual(proposal.budget.fixedVCPUs, 4)
        XCTAssertEqual(proposal.seats.limit, 1, "it holds one of the two macOS seats")
        XCTAssertFalse(proposal.commands.contains { $0.command.contains("run-mac-01") }, "\(proposal.commands)")
        XCTAssertFalse(proposal.presets.contains { $0.vms.contains("run-mac-01") }, "no preset stops it")
    }

    func testAStoppedRunVMIsNeverPickedAsTheDevMacEither() {
        let machines = [VMLayout.Machine(name: "run-mac-01", guest: .darwin, use: .manualVM, isProtected: true)]
        let proposal = VMSizing.recommend(quietInput(machines: machines))
        XCTAssertFalse(proposal.commands.contains { $0.command.contains("run-mac-01") })
        XCTAssertFalse(proposal.presets.contains { $0.vms.contains("run-mac-01") })
    }

    func testTheShortfallNeverOffersAProtectedGuestOrOneThatFreesNothing() throws {
        var input = crowded
        input.guests.append(VMSizing.Guest(name: "claimed-by-pid", guest: .other, size: size(8, 64), foreign: true, isProtected: true))
        input.guests.append(VMSizing.Guest(name: "pool-runner", guest: .darwin, size: size(4, 64), managed: true))
        input.guests.append(VMSizing.Guest(name: "plain-dev", guest: .darwin, size: size(4, 64)))
        let short = try XCTUnwrap(VMSizing.recommend(input).shortfall)
        XCTAssertFalse(short.stop.contains { ["claimed-by-pid", "box-1", "pool-runner", "plain-dev"].contains($0.name) }, "\(short.stop)")
    }

    func testTheAgentVMCountsInTheShortfallAndIsNotProposedDuringOne() throws {
        let host = VMSizing.Host(cpus: 16, memoryBytes: 32 << 30)
        let pools: [VMLayout.System: VMSizing.Pool] = [
            .mac: VMSizing.Pool(configured: 0, maximum: 2, template: "ci-mac-01", templateSize: size(4, 8)),
            .lnx: VMSizing.Pool(configured: 0, maximum: 4, template: "ci-lnx-01", templateSize: size(2, 4))
        ]
        let fixed = [VMSizing.Guest(name: "other-tool", guest: .other, size: size(2, 7), foreign: true)]
        let withAgent = VMSizing.recommend(VMSizing.Input(
            host: host, guests: fixed, machines: [VMLayout.Machine(name: "agt-lnx-01", guest: .linux, use: .manualVM)], pools: pools
        ))
        XCTAssertNotNil(withAgent.shortfall, "13 GiB left; a dev VM at its floor, the agent VM and one CI guest need 18")
        XCTAssertEqual(withAgent.roles.first { $0.role == "agt" }?.count, 0, "nothing is proposed during a shortfall")
        XCTAssertEqual(withAgent.roles.first { $0.role == "dev" }?.count, 0)
        let without = VMSizing.recommend(VMSizing.Input(host: host, guests: fixed, pools: pools))
        XCTAssertNil(without.shortfall, "without the agent VM 12 GiB are enough")
    }

    func testAGuestIsGivenBackOnlyWhileTheQueueWaitIsWellUnderTheTarget() throws {
        func history(wait: Double?) -> VMSizing.History {
            VMSizing.History(windowDays: 14, pools: [
                .mac: VMSizing.PoolHistory(
                    jobs: 40, queueWaitP90Seconds: wait, meanDurationSeconds: 300, peakArrivalsPerHour: 1, peakMemoryP90Bytes: 4 << 30,
                    cpuP90Percent: 200, jobSize: size(4, 8)
                )
            ])
        }
        func count(_ wait: Double?) throws -> Int {
            let proposal = VMSizing.recommend(quietInput(history: history(wait: wait), configuredMac: 2))
            return try XCTUnwrap(proposal.pools.first { $0.pool == "macOS" }).count
        }
        XCTAssertEqual(try count(30), 1, "well under half the 120 s target: one guest is given back")
        XCTAssertEqual(try count(90), 2, "between half the target and the target: the pool is held")
        XCTAssertEqual(try count(60), 1, "exactly half the target still gives one back")
        XCTAssertEqual(try count(nil), 2, "no queue figure is no reason to give one back")
    }

    func testTheDefaultedGuestSizeIsNamedForItsOwnSystemAndOnlyWhenNothingGaveASize() throws {
        func history(_ jobSize: VMSizing.Size?) -> VMSizing.History {
            VMSizing.History(windowDays: 14, pools: [
                .lnx: VMSizing.PoolHistory(jobs: 40, queueWaitP90Seconds: 10, meanDurationSeconds: 300, peakArrivalsPerHour: 2, jobSize: jobSize)
            ])
        }
        let sized = VMSizing.recommend(quietInput(history: history(size(4, 8))))
        XCTAssertFalse(sized.defaults.contains { $0.name.hasPrefix("guestSize") && $0.name.contains("inux") }, "\(sized.defaults.map(\.name))")
        let unsized = VMSizing.recommend(quietInput(history: history(nil)))
        XCTAssertTrue(unsized.defaults.contains { $0.name == "guestSize.linux" }, "\(unsized.defaults.map(\.name))")
    }

    func testARunningProtectedDevMacIsCountedOnceAndNeitherTaggedNorStoppedByAPreset() throws {
        let machines = [VMLayout.Machine(name: "dev-mac-01", guest: .darwin, use: .manualVM, isProtected: true, isRunning: true)]
        let guests = [VMSizing.Guest(name: "dev-mac-01", guest: .darwin, size: size(4, 16))]
        let proposal = VMSizing.recommend(quietInput(machines: machines, guests: guests, configuredMac: 2))
        let dev = try XCTUnwrap(proposal.roles.first { $0.role == "dev" })
        XCTAssertEqual(dev.system, "mac")
        XCTAssertEqual(dev.existing, ["dev-mac-01"])
        XCTAssertEqual(dev.count, 0, "it is already among the fixed guests, so no second dev VM is sized")
        XCTAssertTrue(dev.note?.contains("protected") == true, "\(String(describing: dev.note))")
        XCTAssertEqual(proposal.budget.fixedMemoryGiB, 16)
        XCTAssertEqual(proposal.seats.limit, 1, "it holds one seat, once")
        XCTAssertEqual(proposal.seats.ciDay, proposal.seats.ciNight, "a dev VM that is never stopped takes no seat by day only")
        XCTAssertEqual(proposal.seats.ciNight, 1)
        XCTAssertFalse(proposal.commands.contains { $0.command.contains("dev-mac-01") }, "\(proposal.commands)")
        XCTAssertFalse(proposal.presets.contains { $0.vms.contains("dev-mac-01") || $0.when.contains("stopped") }, "\(proposal.presets)")
        XCTAssertFalse(proposal.notes.contains { $0.contains("is stopped when the night preset") }, "\(proposal.notes)")
        let free = VMSizing.recommend(quietInput(machines: [], guests: [], configuredMac: 2))
        XCTAssertEqual(proposal.budget.memoryGiB + 16, free.budget.memoryGiB, "its memory leaves the budget once")
        XCTAssertLessThanOrEqual(VMSizingFixtures.proposedGuestMemoryGiB(proposal) + 16 + dev.memoryGiB, proposal.budget.memoryCeilingGiB)
    }

    func testAStoppedProtectedDevMacKeepsItsSeatAndNothingStopsIt() {
        let machines = [VMLayout.Machine(name: "dev-mac-01", guest: .darwin, use: .manualVM, isProtected: true)]
        let proposal = VMSizing.recommend(quietInput(machines: machines, configuredMac: 2))
        XCTAssertEqual(proposal.seats.limit, 1)
        XCTAssertEqual(proposal.seats.ciDay, proposal.seats.ciNight)
        XCTAssertFalse(proposal.commands.contains { $0.command.contains("dev-mac-01") })
        XCTAssertFalse(proposal.presets.contains { $0.vms.contains("dev-mac-01") })
    }

    func testAMacOSAgentVMTakesASeatSoThreeMacOSGuestsAreNeverProposed() throws {
        let machines = [
            VMLayout.Machine(name: "agt-mac-01", guest: .darwin, use: .manualVM, isRunning: true),
            VMLayout.Machine(name: "dev-mac-01", guest: .darwin, use: .manualVM, isRunning: true)
        ]
        let guests = [
            VMSizing.Guest(name: "agt-mac-01", guest: .darwin, size: size(2, 6)),
            VMSizing.Guest(name: "dev-mac-01", guest: .darwin, size: size(4, 16))
        ]
        let proposal = VMSizing.recommend(quietInput(machines: machines, guests: guests, configuredMac: 2))
        XCTAssertEqual(proposal.seats.limit, 1, "the agent VM holds one of the two seats")
        XCTAssertEqual(proposal.seats.ciDay, 0, "dev takes the other by day")
        XCTAssertLessThanOrEqual(proposal.seats.ciNight + 1, 2, "at night CI and the agent VM")
        let ci = proposal.roles.first { $0.role == "ci" && $0.system == "mac" }?.count ?? 0
        XCTAssertLessThanOrEqual(ci + 1, 2, "CI and the agent VM")
        let planned = proposal.seats.ciDay + 1 + 1
        XCTAssertLessThanOrEqual(planned, 2, "ci by day, the agent VM and dev")
    }

    func testAProtectedRunningAgentVMIsCountedOnceNotAlsoReserved() throws {
        let machines = [VMLayout.Machine(name: "agt-mac-01", guest: .darwin, use: .manualVM, isProtected: true, isRunning: true)]
        let guests = [VMSizing.Guest(name: "agt-mac-01", guest: .darwin, size: size(2, 6))]
        let proposal = VMSizing.recommend(quietInput(machines: machines, guests: guests))
        let agent = try XCTUnwrap(proposal.roles.first { $0.role == "agt" })
        XCTAssertEqual(agent.count, 0, "it is among the fixed guests already")
        XCTAssertEqual(proposal.budget.fixedMemoryGiB, 6)
        XCTAssertEqual(proposal.seats.limit, 1, "one seat, taken once")
        let free = VMSizing.recommend(quietInput(machines: [], guests: [])).budget
        XCTAssertEqual(proposal.budget.memoryGiB + 6, free.memoryGiB)
    }

    func testTheDefaultedGuestSizeIsLoggedOnlyWhileHistoryLeavesAFieldOpen() {
        func defaulted(peak: UInt64?, cpu: Double?) -> Bool {
            let history = VMSizing.History(windowDays: 14, pools: [
                .lnx: VMSizing.PoolHistory(jobs: 40, queueWaitP90Seconds: 10, meanDurationSeconds: 300, peakArrivalsPerHour: 2, peakMemoryP90Bytes: peak, cpuP90Percent: cpu)
            ])
            return VMSizing.recommend(quietInput(history: history)).defaults.contains { $0.name == "guestSize.linux" }
        }
        XCTAssertFalse(defaulted(peak: 6 << 30, cpu: 300), "memory and CPU both overwrite the default")
        XCTAssertTrue(defaulted(peak: 6 << 30, cpu: nil))
        XCTAssertTrue(defaulted(peak: nil, cpu: 300))
    }
}
