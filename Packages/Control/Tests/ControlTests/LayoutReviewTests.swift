import ControlProtocol
import Foundation
import XCTest

/// A read-only caller may not make the app read a folder, and images list keeps `machines` for VMs only.
@MainActor
final class LayoutReviewTests: LayoutHarnessTestCase {
    private func ask(_ rig: SlotRig, _ argv: [String], readOnly: Bool) async throws -> [String: Any] {
        var request = ControlRequest(argv: argv)
        request.readOnly = readOnly
        let data = await rig.world.service.handle(request)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    func testAReadOnlyCallerMayNameTraitsButNotAFolder() async throws {
        let (rig, _) = try await started()
        let folder = FileManager.default.temporaryDirectory.path(percentEncoded: false)
        for command in [["layout", "check"], ["layout", "plan", "--dry-run"]] {
            let refused = try await ask(rig, command + ["--project", folder], readOnly: true)
            XCTAssertEqual(refused["ok"] as? Bool, false, "\(command)")
            XCTAssertEqual((refused["error"] as? [String: Any])?["code"] as? String, "readOnly", "\(command)")
            let missing = try await ask(rig, command + ["--project", "/no/such/folder"], readOnly: true)
            XCTAssertEqual((missing["error"] as? [String: Any])?["code"] as? String, "readOnly", "a folder's existence is not probed either")
            let allowed = try await ask(rig, command + ["--needs", "usb"], readOnly: true)
            XCTAssertEqual(allowed["ok"] as? Bool, true, "\(command): \(allowed)")
            let owner = try await ask(rig, command + ["--project", folder], readOnly: false)
            XCTAssertEqual(owner["ok"] as? Bool, true, "the owner may read a folder")
        }
    }

    func testImagesListKeepsMachinesForVMsAndAddsPlacesWithTheHost() async throws {
        let (_, harness) = try await started()
        let reply = try await run(harness, ["images", "list"])
        let result = reply.result
        let machines = try XCTUnwrap(result["machines"] as? [[String: Any]])
        let places = try XCTUnwrap(result["places"] as? [[String: Any]])
        XCTAssertTrue(machines.allSatisfy { $0["where"] as? String == "vm" && $0["use"] as? String != "host" }, "\(machines)")
        XCTAssertEqual(places.first?["where"] as? String, "host")
        XCTAssertEqual(places.count, machines.count + 1)
    }
}
