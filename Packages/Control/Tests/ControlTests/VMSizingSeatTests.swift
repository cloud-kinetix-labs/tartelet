import ControlProtocol
import XCTest

/// The two macOS seats are never over-promised, a machine in another Tart library is never planned, and a qa VM is never named to stop.
final class VMSizingSeatTests: XCTestCase {
    private func size(_ vcpus: Int, _ gib: UInt64) -> VMSizing.Size {
        VMSizing.Size(vcpus: vcpus, memoryBytes: gib << 30)
    }

    private var roomyHost: VMSizing.Host {
        VMSizing.Host(cpus: 16, memoryBytes: 128 << 30)
    }

    private func macCount(_ proposal: VMSizing.Proposal, _ role: String) -> Int {
        proposal.roles.filter { $0.role == role && $0.system == "mac" }.reduce(0) { $0 + $1.count }
    }

    func testAMachineInAnotherLibraryIsNeverPlannedWhateverItsName() {
        let machines = [
            VMLayout.Machine(name: "agt-mac-01", guest: .darwin, use: .manualVM, isManaged: false),
            VMLayout.Machine(name: "ci-mac-01", guest: .darwin, use: .manualVM, isManaged: false),
            VMLayout.Machine(name: "dev-mac-01", guest: .darwin, use: .manualVM, isManaged: false),
            VMLayout.Machine(name: "dev-mac-02", guest: .darwin, use: .manualVM)
        ]
        let proposal = VMSizing.recommend(VMSizing.Input(host: roomyHost, machines: machines))
        for name in ["agt-mac-01", "ci-mac-01", "dev-mac-01"] {
            XCTAssertFalse(proposal.roles.contains { $0.existing.contains(name) }, "\(name): \(proposal.roles)")
            XCTAssertFalse(proposal.presets.contains { $0.vms.contains(name) }, "\(name): \(proposal.presets)")
            XCTAssertFalse(proposal.commands.contains { $0.command.contains(name) }, "\(name): \(proposal.commands)")
        }
        XCTAssertNil(proposal.roles.first { $0.role == "agt" }, "\(proposal.roles)")
        XCTAssertEqual(proposal.seats.limit, 2, "a stopped machine in another library holds no seat")
        XCTAssertTrue(proposal.commands.contains { $0.command == "tartelet slots role add dev-mac-02" }, "\(proposal.commands)")
    }

    func testAnAgentAndADevVMAreNotProposedWithoutASeat() {
        let machines = [
            VMLayout.Machine(name: "agt-mac-01", guest: .darwin, use: .manualVM),
            VMLayout.Machine(name: "dev-mac-01", guest: .darwin, use: .manualVM)
        ]
        let other = VMSizing.Guest(name: "scratch-vm", guest: .darwin, size: size(4, 8), foreign: true)
        let proposal = VMSizing.recommend(VMSizing.Input(host: roomyHost, guests: [other], machines: machines))
        XCTAssertEqual(macCount(proposal, "agt"), 1, "the agent VM takes the one seat left")
        XCTAssertEqual(macCount(proposal, "dev"), 0, "no seat is left for the dev VM: \(proposal.roles)")
        XCTAssertTrue(proposal.roles.first { $0.role == "dev" }?.note?.contains("no macOS seat") == true, "\(proposal.roles)")
        XCTAssertEqual(proposal.seats.ciDay, 0)
        XCTAssertFalse(proposal.commands.contains { $0.command.contains("dev-mac-01") }, "\(proposal.commands)")
        XCTAssertEqual(proposal.roles.first { $0.role == "dev" }?.memoryGiB, 0, "a dev VM that is not proposed takes no memory")
    }

    func testADevVMThatRunsKeepsItsSeatBeforeAStoppedAgent() {
        let machines = [
            VMLayout.Machine(name: "agt-mac-01", guest: .darwin, use: .manualVM),
            VMLayout.Machine(name: "dev-mac-01", guest: .darwin, use: .manualVM, isRunning: true)
        ]
        let guests = [
            VMSizing.Guest(name: "scratch-vm", guest: .darwin, size: size(4, 8), foreign: true),
            VMSizing.Guest(name: "dev-mac-01", guest: .darwin, size: size(4, 16))
        ]
        let proposal = VMSizing.recommend(VMSizing.Input(host: roomyHost, guests: guests, machines: machines))
        XCTAssertEqual(macCount(proposal, "dev"), 1)
        XCTAssertEqual(macCount(proposal, "agt"), 0, "\(proposal.roles)")
    }

    /// Every mix of macOS guests: those running now plus those the proposal adds stay within two, by day and at night.
    func testNoMixOfGuestsGetsAThirdMacOSGuest() {
        let states = ["none", "stopped", "running", "protectedStopped", "protectedRunning"]
        var over: [String] = []
        for others in 0 ... 2 {
            for agent in states {
                for dev in states + ["linux"] {
                    for qa in [false, true] {
                        var machines: [VMLayout.Machine] = []
                        var guests = (0 ..< others).map { VMSizing.Guest(name: "other-\($0)", guest: .darwin, size: size(4, 8), foreign: true) }
                        func add(_ name: String, _ state: String) {
                            guard state != "none" else {
                                return
                            }
                            let running = state.hasSuffix("unning")
                            let isProtected = state.hasPrefix("protected")
                            machines.append(VMLayout.Machine(name: name, guest: .darwin, use: .manualVM, isProtected: isProtected, isRunning: running))
                            if running {
                                guests.append(VMSizing.Guest(name: name, guest: .darwin, size: size(4, 8), isProtected: isProtected))
                            }
                        }
                        add("agt-mac-01", agent)
                        if dev == "linux" {
                            machines.append(VMLayout.Machine(name: "dev-lnx-01", guest: .linux, use: .manualVM))
                        } else {
                            add("dev-mac-01", dev)
                        }
                        add("qa-mac-01", qa ? "running" : "none")
                        let running = guests.count { $0.guest == .darwin }
                        guard running <= 2 else {
                            continue
                        }
                        let pool = VMSizing.Pool(configured: 2, maximum: 2, template: "ci-mac-01", templateSize: size(4, 8))
                        let host = VMSizing.Host(cpus: 24, memoryBytes: 192 << 30)
                        let proposal = VMSizing.recommend(VMSizing.Input(host: host, guests: guests, machines: machines, pools: [.mac: pool]))
                        let devAdds = macCount(proposal, "dev") == 1 && !guests.contains { $0.name == "dev-mac-01" } ? 1 : 0
                        let agentAdds = macCount(proposal, "agt") == 1 && !guests.contains { $0.name == "agt-mac-01" } ? 1 : 0
                        let devRuns = guests.contains { $0.name == "dev-mac-01" && !$0.isProtected } ? 1 : 0
                        let stopsDevAtNight = proposal.presets.contains { $0.name == VMSizing.nightPresetName }
                        let day = running + devAdds + agentAdds + proposal.seats.ciDay
                        let night = running - (stopsDevAtNight ? devRuns : 0) + agentAdds + (stopsDevAtNight ? 0 : devAdds) + proposal.seats.ciNight
                        if day > 2 || night > 2 {
                            let roles = proposal.roles.map { "\($0.role)/\($0.system)x\($0.count)" }
                            over.append("others=\(others) agent=\(agent) dev=\(dev) qa=\(qa): day=\(day) night=\(night) roles=\(roles)")
                        }
                    }
                }
            }
        }
        XCTAssertTrue(over.isEmpty, over.joined(separator: "\n"))
    }

    func testAQAGuestIsNeverNamedToStop() throws {
        let guests = [
            VMSizing.Guest(name: "scratch-1", guest: .darwin, size: size(6, 20), foreign: true),
            VMSizing.Guest(name: "qa-mac-01", guest: .darwin, size: size(4, 16)),
            VMSizing.Guest(name: "run-lnx-01", guest: .linux, size: size(4, 8))
        ]
        let machines = [
            VMLayout.Machine(name: "qa-mac-01", guest: .darwin, use: .manualVM, isRunning: true),
            VMLayout.Machine(name: "run-lnx-01", guest: .linux, use: .manualVM, isRunning: true)
        ]
        let proposal = VMSizing.recommend(VMSizing.Input(host: VMSizing.Host(cpus: 16, memoryBytes: 64 << 30), guests: guests, machines: machines))
        let short = try XCTUnwrap(proposal.shortfall)
        XCTAssertEqual(short.stop.map(\.name), ["scratch-1"], "only the other library's guest may be named: \(short.stop)")
        XCTAssertEqual(short.needed, 8, "both seats are taken, so CI needs no floor: a dev VM at 8 GiB")
    }

    /// Another library's guest that shares a managed VM's name cannot be told apart from it in "Stopping <name>", so it is never named.
    private func stopList(twin: String, system: VMLayout.Guest, managedRuns: Bool, protected: Bool = false) throws -> VMSizing.Shortfall {
        let guests = [VMSizing.Guest(name: twin, guest: system, size: size(6, 20), foreign: true)]
            + (managedRuns ? [VMSizing.Guest(name: twin, guest: system, size: size(4, 16), isProtected: protected)] : [])
            + [VMSizing.Guest(name: "other-1", guest: .linux, size: size(4, 8), foreign: true)]
        let machines = [VMLayout.Machine(name: twin, guest: system, use: .manualVM, isProtected: protected, isRunning: managedRuns)]
        let proposal = VMSizing.recommend(VMSizing.Input(host: VMSizing.Host(cpus: 16, memoryBytes: 64 << 30), guests: guests, machines: machines))
        return try XCTUnwrap(proposal.shortfall)
    }

    func testAGuestOfAnotherLibraryNamedLikeAQAOrRunVMIsNeverNamedToStop() throws {
        for (twin, system) in [("qa-mac-01", VMLayout.Guest.darwin), ("run-mac-01", .darwin), ("qa-lnx-01", .linux), ("run-lnx-01", .linux)] {
            for managedRuns in [true, false] {
                let short = try stopList(twin: twin, system: system, managedRuns: managedRuns)
                XCTAssertFalse(short.stop.map(\.name).contains(twin), "\(twin) (managed VM runs: \(managedRuns)): \(short.stop)")
                XCTAssertFalse(short.why.contains("Stopping \(twin)"), "\(twin): \(short.why)")
            }
        }
    }

    func testAGuestOfAnotherLibraryNamedLikeAProtectedVMIsNeverNamedToStop() throws {
        let short = try stopList(twin: "keep-lnx-01", system: .linux, managedRuns: true, protected: true)
        XCTAssertFalse(short.stop.map(\.name).contains("keep-lnx-01"), "\(short.stop)")
    }

    func testAGuestOfAnotherLibraryWithAnUnrelatedNameIsStillNamedToStop() throws {
        let short = try stopList(twin: "qa-mac-01", system: .darwin, managedRuns: true)
        XCTAssertEqual(short.stop.map(\.name), ["other-1"], "a free name is still a candidate when it frees enough: \(short)")
    }

    func testTheShortfallExplanationReadsAsASentence() throws {
        let seats = [
            VMSizing.Guest(name: "scratch-1", guest: .darwin, size: size(4, 16), foreign: true),
            VMSizing.Guest(name: "scratch-2", guest: .darwin, size: size(4, 16), foreign: true)
        ]
        let host = VMSizing.Host(cpus: 16, memoryBytes: 32 << 30)
        let alone = try XCTUnwrap(VMSizing.recommend(VMSizing.Input(host: host, guests: seats, machines: [])).shortfall)
        XCTAssertTrue(alone.why.contains("a dev VM at its floor needs 8 GiB"), alone.why)
        let linux = [VMSizing.Guest(name: "scratch-3", guest: .linux, size: size(4, 20), foreign: true)]
        let smaller = VMSizing.Host(cpus: 16, memoryBytes: 24 << 30)
        let both = try XCTUnwrap(VMSizing.recommend(VMSizing.Input(host: smaller, guests: linux, machines: [])).shortfall)
        XCTAssertTrue(both.why.contains("a dev VM at its floor and one CI guest at its floor need "), both.why)
    }

    func testAGuestInAnotherLibraryNeverStandsForAStoppedManagedVMOfTheSameName() throws {
        let other = VMSizing.Guest(name: "agt-mac-01", guest: .darwin, size: size(4, 8), foreign: true)
        let agent = VMSizing.recommend(VMSizing.Input(
            host: roomyHost, guests: [other], machines: [VMLayout.Machine(name: "agt-mac-01", guest: .darwin, use: .manualVM)]
        ))
        XCTAssertEqual(macCount(agent, "agt"), 1, "the managed agent VM is stopped; the other library's guest is not it: \(agent.roles)")
        XCTAssertNil(agent.roles.first { $0.role == "agt" }?.note, "it is not protected and does not run")

        let named = VMSizing.Guest(name: "dev-mac-01", guest: .darwin, size: size(4, 8), foreign: true)
        let dev = VMSizing.recommend(VMSizing.Input(
            host: roomyHost, guests: [named],
            machines: [VMLayout.Machine(name: "dev-mac-01", guest: .darwin, use: .manualVM, isProtected: true)]
        ))
        XCTAssertEqual(dev.seats.ciNight, 0, "the other guest and the protected dev VM keep a seat each: \(dev.seats)")
    }

    func testAManagedVMIsNotMissedBecauseAnotherLibrarysMachineOfTheSameNameComesFirst() throws {
        let machines = [
            VMLayout.Machine(name: "qa-mac-01", guest: .darwin, use: .manualVM, isManaged: false),
            VMLayout.Machine(name: "qa-mac-01", guest: .darwin, use: .manualVM, isRunning: true)
        ]
        let guests = [VMSizing.Guest(name: "qa-mac-01", guest: .darwin, size: size(4, 16))]
        let proposal = VMSizing.recommend(VMSizing.Input(host: roomyHost, guests: guests, machines: machines))
        XCTAssertEqual(proposal.budget.fixedMemoryGiB, 16, "the running managed qa VM is fixed capacity")
        XCTAssertEqual(proposal.seats.limit, 1)
    }

    func testNoCIFloorIsAddedForAPoolThatHasNoSeat() {
        let machines = [
            VMLayout.Machine(name: "agt-mac-01", guest: .darwin, use: .manualVM),
            VMLayout.Machine(name: "dev-mac-01", guest: .darwin, use: .manualVM, isProtected: true)
        ]
        let tight = VMSizing.Host(cpus: 16, memoryBytes: 28 << 30)
        let proposal = VMSizing.recommend(VMSizing.Input(host: tight, machines: machines))
        XCTAssertEqual(proposal.seats.ciNight, 0, "the dev and agent VMs take both seats")
        XCTAssertNil(proposal.shortfall, "a dev VM and the agent VM fit; CI has no seat, so it needs no room: \(String(describing: proposal.shortfall))")
        XCTAssertEqual(macCount(proposal, "agt"), 1)
    }

    func testNothingProposedIsNeverAShortfall() {
        let guests = [
            VMSizing.Guest(name: "scratch-1", guest: .darwin, size: size(6, 60), foreign: true),
            VMSizing.Guest(name: "scratch-2", guest: .darwin, size: size(6, 60), foreign: true)
        ]
        let machines = [VMLayout.Machine(name: "dev-mac-01", guest: .darwin, use: .manualVM)]
        let proposal = VMSizing.recommend(VMSizing.Input(host: VMSizing.Host(cpus: 16, memoryBytes: 128 << 30), guests: guests, machines: machines))
        XCTAssertEqual(macCount(proposal, "dev"), 0, "no seat is left for it")
        XCTAssertNil(proposal.shortfall, "no VM is proposed, so no floor is missed")
    }
}

