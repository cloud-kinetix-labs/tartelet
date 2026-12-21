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
}
