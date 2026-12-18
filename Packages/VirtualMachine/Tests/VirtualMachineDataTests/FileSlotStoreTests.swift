import Foundation
import VirtualMachineData
import VirtualMachineDomain
import XCTest

final class FileSlotStoreTests: XCTestCase {
    private var folder = URL(fileURLWithPath: "/")

    override func setUp() {
        super.setUp()
        folder = FileManager.default.temporaryDirectory.appending(path: "slots-\(UUID().uuidString)")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: folder)
        super.tearDown()
    }

    private func writeReport(_ text: String) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(text.utf8).write(to: folder.appending(path: FileSlotStore.reportFile))
    }

    func testAnEmptyFolderHasNoPlanDefaultRolesAndAMissingReport() throws {
        let store = FileSlotStore(directory: folder)
        XCTAssertNil(try store.loadPlan())
        XCTAssertEqual(try store.loadConfig(), SlotsConfig())
        XCTAssertEqual(store.readReport(), .missing)
    }

    func testThePlanFileIsTheDocumentedContract() throws {
        let store = FileSlotStore(directory: folder)
        let plan = SlotPlan(generation: 7, split: SlotSplit(pool: 1, vms: ["qa-1"]), updatedAt: Date(timeIntervalSince1970: 1_800_000_000))
        try store.savePlan(plan)
        let written = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: folder.appending(path: FileSlotStore.planFile))) as? [String: Any])
        XCTAssertEqual(written["schema"] as? Int, 1)
        XCTAssertEqual(written["generation"] as? Int, 7)
        XCTAssertEqual(written["externalPool"] as? [String: Int], ["macOS": 1])
        XCTAssertEqual(written["vms"] as? [String], ["qa-1"])
        XCTAssertEqual(written["updatedAt"] as? String, "2027-01-15T08:00:00Z")
        XCTAssertEqual(try store.loadPlan(), plan)
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))
        XCTAssertEqual(leftovers, [FileSlotStore.planFile], "an atomic write leaves no temporary file behind")
    }

    func testAReportWithFractionalSecondsIsRead() throws {
        try writeReport(#"{"schema":1,"appliedGeneration":7,"macOS":{"running":1,"starting":0,"busy":1},"notes":["n"],"updatedAt":"2027-01-15T08:00:00.250Z"}"#)
        guard case let .report(report) = FileSlotStore(directory: folder).readReport() else {
            return XCTFail("not read")
        }
        XCTAssertEqual(report.appliedGeneration, 7)
        XCTAssertEqual(report.holding, 1)
        XCTAssertEqual(report.updatedAt.timeIntervalSince1970, 1_800_000_000.25, accuracy: 0.001)
    }

    func testAReportOfAnUnknownSchemaOrShapeIsUnreadableNotMissing() throws {
        try writeReport(#"{"schema":2,"appliedGeneration":7}"#)
        XCTAssertEqual(FileSlotStore(directory: folder).readReport(), .unreadable("its schema is 2; this app reads 1"))
        try writeReport("not json")
        guard case .unreadable = FileSlotStore(directory: folder).readReport() else {
            return XCTFail("garbage must not read as missing")
        }
    }
}
