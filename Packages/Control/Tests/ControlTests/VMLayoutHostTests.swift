import ControlProtocol
import XCTest

/// The host as a fifth place: which stages of a project a VM can do and which need the bare-metal Mac.
final class VMLayoutHostTests: XCTestCase {
    private let host = VMLayout.HostPlace(name: "this-mac", cpus: 16, memoryBytes: 128 << 30)

    private func runsOn(_ needs: VMLayout.HostNeeds) -> [String: String] {
        Dictionary(uniqueKeysWithValues: needs.stages.map { ($0.stage, $0.runsOn) })
    }

    func testAProjectWithNoTraitRunsEveryStageInAVM() {
        let needs = VMLayout.needs(traits: [], host: host)
        XCTAssertEqual(needs.stages.map(\.stage), ["build", "unit-tests", "ci", "e2e", "release"])
        XCTAssertTrue(needs.stages.allSatisfy { $0.runsOn == "vm" })
        XCTAssertNil(needs.reserve, "no stage needs the host, so the Mac keeps nothing back")
    }

    func testAHypervisorAppCanBeTestedInCIButItsEndToEndRunsOnTheHost() throws {
        let needs = VMLayout.needs(traits: [.hypervisor], host: host)
        XCTAssertEqual(runsOn(needs), ["build": "vm", "unit-tests": "vm", "ci": "vm", "e2e": "host", "release": "vm"])
        let e2e = try XCTUnwrap(needs.stages.first { $0.stage == "e2e" })
        XCTAssertEqual(e2e.traits, ["hypervisor"])
        XCTAssertTrue(e2e.reason.contains("hv_vm_create"), "the reason is a measured fact: \(e2e.reason)")
    }

    func testEachTraitPutsItsStageOnTheHost() {
        let release = VMLayout.needs(traits: [.keychain], host: host)
        XCTAssertEqual(runsOn(release)["release"], "host", "the signing identities are in the host's keychain")
        XCTAssertEqual(runsOn(release)["e2e"], "vm")
        for trait in [VMLayout.Trait.usb, .gpu, .systemExtension, .privacy, .bluetooth, .camera, .microphone] {
            let needs = VMLayout.needs(traits: [trait], host: host)
            XCTAssertEqual(runsOn(needs)["e2e"], "host", trait.rawValue)
            XCTAssertEqual(runsOn(needs)["build"], "vm", trait.rawValue)
            XCTAssertEqual(needs.traits, [trait.rawValue])
        }
    }

    func testTheHostKeepsCPUAndMemoryFreeForTheStagesItRunsAndNeverMoreThanHalf() throws {
        let big = VMLayout.HostPlace(name: "big", cpus: 32, memoryBytes: 128 << 30)
        let hypervisor = try XCTUnwrap(VMLayout.needs(traits: [.hypervisor], host: big).reserve)
        XCTAssertEqual([hypervisor.cpus, hypervisor.memoryGiB], [12, 32], "the stage, plus the two guests a test starts")
        let local = try XCTUnwrap(VMLayout.needs(traits: [.hypervisor, .gpu], host: big).reserve)
        XCTAssertEqual(try XCTUnwrap(VMLayout.needs(traits: [.hypervisor], host: host).reserve).cpus, 8, "half of 16 cores")
        XCTAssertEqual(local.memoryGiB, 48, "plus room for a local model")
        let small = try XCTUnwrap(VMLayout.needs(
            traits: [.hypervisor, .gpu], host: VMLayout.HostPlace(name: "small", cpus: 8, memoryBytes: 32 << 30)
        ).reserve)
        XCTAssertEqual([small.cpus, small.memoryGiB], [4, 16], "half of the Mac at most")
    }

    func testCheckAndPlanCarryTheStagesAndNothingWithoutTraits() {
        let needs = VMLayout.needs(traits: [.hypervisor], evidence: ["hypervisor: Sources/App.swift"], host: host)
        XCTAssertEqual(VMLayout.check([], host: host, needs: needs).host, needs)
        XCTAssertEqual(VMLayout.plan([], host: host, needs: needs).host, needs)
        XCTAssertNil(VMLayout.check([], host: host).host)
        XCTAssertEqual(needs.evidence, ["hypervisor: Sources/App.swift"])
    }
}
