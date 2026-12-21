import ControlProtocol
import XCTest

/// What a proposal says to do: the flags it honours, the tuning limits, the commands that apply it and the steps that follow.
final class VMSizingProposalTests: XCTestCase {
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

    // MARK: Flags

    func testADevShareGivenOnTheCommandLineIsHonouredAndTheCIShortfallIsReported() throws {
        let pools = Fixtures.pools(macOS: 2, macOSTemplate: true)
        let proposal = recommend(pools: pools, options: VMSizing.Options(devShare: 0.6))
        let dev = try XCTUnwrap(role(proposal, "dev", "lnx"))
        XCTAssertGreaterThanOrEqual(dev.vcpus, 7, "60% of 12 vCPUs")
        XCTAssertGreaterThanOrEqual(dev.memoryGiB, 50, "60% of 89 GiB")
        XCTAssertTrue(proposal.defaults.contains { $0.name == "devShare" && $0.value.contains("60") }, "\(proposal.defaults)")
        XCTAssertFalse(proposal.defaults.contains { $0.name == "devShareCap" }, "the cap is a default; a share given is not")
        assertWithinBudget(proposal)
    }

    // MARK: Limits, commands, next steps

    func testAutotuneLimitsStayInsideWhatTheBudgetCanCarry() throws {
        let proposal = recommend(pools: Fixtures.pools(macOS: 2, macOSTemplate: true))
        XCTAssertEqual(proposal.autotune.macOSCount, "1-2")
        XCTAssertNil(proposal.autotune.linuxCount, "no Linux guests are proposed, so no limits would let tuning start any")
        let sizes = try XCTUnwrap(proposal.autotune.vcpus.split(separator: "-").compactMap { Int($0) })
        XCTAssertEqual(sizes.count, 2)
        XCTAssertGreaterThanOrEqual(sizes[1], try XCTUnwrap(pool(proposal, "macOS")).vcpus)
        XCTAssertLessThanOrEqual(sizes[1] * 2, proposal.budget.vcpus, "even the largest size fits twice beside the dev floor")
        XCTAssertTrue(proposal.autotune.memoryGiB.contains("-"))
    }

    func testEachProposalComesWithTheExactCommandsThatWouldApplyIt() throws {
        let proposal = recommend(pools: Fixtures.pools(macOS: 0, macOSTemplate: true))
        let commands = proposal.commands.map(\.command)
        XCTAssertTrue(commands.contains("tartelet slots preset save ci --pool 2"), "\(commands)")
        XCTAssertTrue(commands.contains("tartelet settings set macOS.count 2"), "\(commands)")
        XCTAssertTrue(commands.contains { $0.hasPrefix("tartelet settings set autotune.macOS.count 1-2") }, "\(commands)")
        XCTAssertTrue(proposal.commands.allSatisfy { !$0.why.isEmpty }, "every command says why")
    }

    func testACountAlreadyAtTheProposedValueNeedsNoCommand() {
        let proposal = recommend(pools: Fixtures.pools(macOS: 2, macOSTemplate: true))
        XCTAssertFalse(proposal.commands.contains { $0.command.hasPrefix("tartelet settings set macOS.count") }, "\(proposal.commands)")
    }

    func testADevMacVMGetsTaggedAsARoleBeforeThePresetsNameIt() throws {
        let machines = [VMLayout.Machine(name: "dev-mac-01", guest: .darwin, use: .manualVM)]
        let proposal = recommend(machines: machines, pools: Fixtures.pools(macOS: 2, macOSTemplate: true))
        let commands = proposal.commands.map(\.command)
        let tag = try XCTUnwrap(commands.firstIndex(of: "tartelet slots role add dev-mac-01"))
        let day = try XCTUnwrap(commands.firstIndex(of: "tartelet slots preset save day --pool 1 --vm dev-mac-01"))
        XCTAssertLessThan(tag, day)
        XCTAssertTrue(commands.contains("tartelet slots preset save night --pool 2"), "\(commands)")
    }

    func testProposedPresetSkipsAnOfflineNameWhenGeneratingADevName() {
        var input = VMSizing.Input(host: Fixtures.quietHost, pools: Fixtures.pools(macOS: 2, macOSTemplate: true))
        input.machines = [VMLayout.Machine(name: "dev", guest: .other, use: .manualVM, isLauncher: true)]
        input.guests = [VMSizing.Guest(name: "dev", guest: .darwin, size: Fixtures.size(4, 16))]
        input.staleReferences = [VMLayout.StaleReference(name: "dev-mac-01", library: "/Volumes/Lab")]
        let proposal = VMSizing.recommend(input)
        XCTAssertEqual(proposal.presets.first { $0.name == "day" }?.vms, ["dev-mac-02"])
    }

    func testProposedPresetReusesAnExistingDevImageAndReportsOfflineReferences() {
        var input = VMSizing.Input(host: Fixtures.quietHost, pools: Fixtures.pools(macOS: 2, macOSTemplate: true))
        input.machines = [VMLayout.Machine(name: "dev", guest: .darwin, use: .unused)]
        input.staleReferences = [VMLayout.StaleReference(name: "dev-mac-01", library: "/Volumes/Lab")]
        let proposal = VMSizing.recommend(input)
        let named = proposal.presets.flatMap(\.vms)
        XCTAssertEqual(proposal.presets.first { $0.name == "day" }?.vms, ["dev"], "an unused image named for dev is the dev VM, so no new name is made")
        XCTAssertFalse(named.contains("dev-mac-01"), "a name whose library is offline is never proposed: \(named)")
        XCTAssertEqual(proposal.staleReferences, input.staleReferences)
    }

    func testTheNextStepsAreTheValidateAndTuneLoop() {
        let next = recommend().next.map(\.command)
        XCTAssertEqual(next, [
            "tartelet analytics host --since 7d",
            "tartelet analytics steps --since 7d",
            "tartelet history import",
            "tartelet analytics diagnose",
            "tartelet allocation check",
            "tartelet analytics autotune run --dry-run"
        ])
    }

    func testAProposalIsTheSameEveryTimeItIsAskedFor() {
        let pools = Fixtures.pools(macOS: 2, linux: 1, macOSTemplate: true, linuxTemplate: true)
        XCTAssertEqual(
            recommend(pools: pools, history: Fixtures.busyHistory), recommend(pools: pools, history: Fixtures.busyHistory)
        )
    }
}
