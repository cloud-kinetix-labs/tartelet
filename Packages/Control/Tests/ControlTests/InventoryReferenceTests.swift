@testable import ControlDomain
import ControlProtocol
import SettingsDomain
import VirtualMachineDomain
import VirtualMachineTestSupport
import XCTest

@MainActor
final class InventoryReferenceTests: XCTestCase {
    func testLayoutHintsReserveOfflineNamesBeforeTheFirstRefresh() async {
        let id = ManualMachineID(library: SlotRig.lab, name: "dev-mac-01")
        let world = World(savedReferences: [ManualMachineReference(id: id, ownership: .external)])
        world.host.libraries[world.selectedLibrary] = ["base": .stopped]
        XCTAssertTrue(world.manualMachines.machines.isEmpty)
        let taken = await world.service.layoutTakenNames()
        XCTAssertEqual(taken, ["base", "dev-mac-01"])
        XCTAssertTrue(VMLayout.hint(for: "desk", system: .mac, taken: taken)?.contains("dev-mac-02") == true)
        XCTAssertEqual(world.manualStore.saves, 0)
    }

    func testOfflineRemovalAdviceRespectsSavedReferencesAndProtection() async throws {
        let references = [
            ManualMachineReference(id: ManualMachineID(library: SlotRig.lab, name: "locked"), ownership: .external),
            ManualMachineReference(id: ManualMachineID(library: SlotRig.lab, name: "shared"), ownership: .external),
            ManualMachineReference(id: ManualMachineID(library: "/Volumes/Other", name: "shared"), ownership: .external),
            ManualMachineReference(id: ManualMachineID(library: SlotRig.lab, name: "guest"), ownership: .persistentCopy),
            ManualMachineReference(id: ManualMachineID(library: SlotRig.lab, name: "base"), ownership: .external)
        ]
        let world = World(savedReferences: references)
        world.host.libraries[world.selectedLibrary] = [:]
        world.host.libraries["/Volumes/Other"] = ["shared": .stopped]
        world.settings[pool: .macOS, \.virtualMachine] = .virtualMachine("base")
        try world.manualMachines.setProtected("locked", true)
        try await world.manualMachines.addLauncher(.example("controller", guestName: "guest"))
        world.host.deletedLibraries.insert(SlotRig.lab)
        let result = try await world.result("images", "list")
        let rows = try XCTUnwrap(result["staleReferences"] as? [[String: String]])
        XCTAssertEqual(rows.count, 4)
        for (name, code, reason) in [
            ("locked", "protected", "protected"), ("shared", "ambiguous", "more than one"),
            ("guest", "hiddenByLauncher", "controller"), ("base", "templateInUse", "template")
        ] {
            let fix = try XCTUnwrap(rows.first { $0["name"] == name }?["fix"])
            XCTAssertFalse(fix.contains("vm remove"), fix)
            XCTAssertTrue(fix.localizedCaseInsensitiveContains(reason), fix)
            let refused = try await world.run("vm", "remove", name)
            XCTAssertEqual((refused["error"] as? [String: Any])?["code"] as? String, code)
        }
        XCTAssertEqual(world.manualStore.saves, 0)
        XCTAssertEqual(world.manualStore.saved.references, references)
        XCTAssertTrue(world.host.deleted.isEmpty)
    }
}
