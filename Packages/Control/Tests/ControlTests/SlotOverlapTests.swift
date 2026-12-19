import Foundation
import VirtualMachineData
import VirtualMachineDomain
import XCTest

/// Two slot writes that overlap. Every request runs on the main actor, but each suspends while it reads the host, and
/// another can run in between. Here the second one runs while the first reads its VMs.
@MainActor
final class SlotOverlapTests: XCTestCase {
    private var rig: SlotRig?

    override func tearDown() async throws {
        rig?.stopServer()
        rig = nil
        try await super.tearDown()
    }

    /// Runs `other` once, in the middle of the next write's read of the host.
    private func duringTheNextRead(_ rig: SlotRig, _ other: @escaping @MainActor (SlotController) async -> Void) {
        let slots = rig.world.slots
        var done = false
        rig.world.host.beforeSpec = {
            guard !done else {
                return
            }
            done = true
            await other(slots)
        }
    }

    private func started() async throws -> SlotRig {
        let rig = try await SlotRig()
        rig.startServer()
        self.rig = rig
        try await rig.standardSetup()
        rig.world.host.beforeSpec = nil
        return rig
    }

    func testTwoOverlappingWritesGetTheirOwnGenerations() async throws {
        let rig = try await started()
        duringTheNextRead(rig) { slots in
            _ = try? await slots.apply(SlotSplit(pool: 1, vms: ["qa-1"]), dryRun: false)
        }
        let outer = try await rig.world.slots.apply(SlotSplit(pool: 2, vms: []), dryRun: false)
        XCTAssertEqual(outer.plan?.generation, 3, "the write that saved second is a newer generation, not the same one")
        XCTAssertEqual(try FileSlotStore(directory: rig.world.slotsFolder).loadPlan()?.generation, 3)
    }

    func testASwitchPreparedAgainstAPlanThatChangedIsRefused() async throws {
        let rig = try await started()
        duringTheNextRead(rig) { slots in
            _ = try? await slots.apply(SlotSplit(pool: 0, vms: ["qa-1"]), dryRun: false)
        }
        do {
            _ = try await rig.world.slots.move(from: "pool", to: "qa-1", dryRun: false)
            XCTFail("a switch derived from a plan that changed meanwhile must be refused")
        } catch let error as SlotError {
            XCTAssertEqual(error.code, .planChanged)
        }
        let plan = try FileSlotStore(directory: rig.world.slotsFolder).loadPlan()
        XCTAssertEqual(plan?.split, SlotSplit(pool: 0, vms: ["qa-1"]), "the other write stands")
    }

    func testAPresetWriteDoesNotUndoARoleOrPresetSavedMeanwhile() async throws {
        let rig = try await started()
        duringTheNextRead(rig) { slots in
            _ = try? await slots.removePreset("two-runners", dryRun: false)
        }
        _ = try await rig.world.slots.savePreset("solo", split: SlotSplit(pool: 1, vms: []), dryRun: false)
        let presets = try FileSlotStore(directory: rig.world.slotsFolder).loadConfig().presets.map(\.name)
        XCTAssertEqual(presets, ["runner-plus-qa", "solo"])
    }

    func testAGuardedWritePreparedAgainstAPlanThatMovedIsRefused() async throws {
        let rig = try await started()
        duringTheNextRead(rig) { slots in
            _ = try? await slots.apply(SlotSplit(pool: 0, vms: ["qa-1"]), dryRun: false)
        }
        do {
            _ = try await rig.world.slots.apply(SlotSplit(pool: 2, vms: []), dryRun: false, ifGeneration: 1)
            XCTFail("a guarded write must not save over a generation it did not read")
        } catch let error as SlotError {
            XCTAssertEqual(error.code, .generationConflict)
            XCTAssertEqual(error.generation, 2)
        }
        let plan = try FileSlotStore(directory: rig.world.slotsFolder).loadPlan()
        XCTAssertEqual(plan?.generation, 2)
        XCTAssertEqual(plan?.split, SlotSplit(pool: 0, vms: ["qa-1"]), "the other write stands")
    }

    func testASplitNamingARoleRemovedMeanwhileIsRefused() async throws {
        let rig = try await started()
        let before = try await rig.world.slots.apply(SlotSplit(pool: 2, vms: []), dryRun: false)
        XCTAssertEqual(before.plan?.generation, 2)
        duringTheNextRead(rig) { slots in
            _ = try? await slots.removeRole("qa-1", dryRun: false)
        }
        do {
            _ = try await rig.world.slots.use(preset: "runner-plus-qa", dryRun: false)
            XCTFail("a plan must not give a seat to a role removed while it was prepared")
        } catch let error as SlotError {
            XCTAssertEqual(error.code, .notFound)
        }
        XCTAssertEqual(try FileSlotStore(directory: rig.world.slotsFolder).loadPlan()?.generation, 2)
    }
}
