import Foundation
import VirtualMachineDomain
import XCTest

/// `layout check` and `layout plan` count the guests the capacity check counts, whichever tool runs them.
@MainActor
final class LayoutRunningGuestsTests: XCTestCase {
    private let mac = GuestSpec(os: .macOS, cpuCount: 4, memoryBytes: 8 << 30)

    func testListsGuestsOfOtherToolsAndGivesMacOSOnesTheirSeat() async throws {
        let world = emptyLibraryWorld()
        world.capacityHost.guests = .known([
            RunningGuest(vmDirectory: "/x/linux.pvm", spec: GuestSpec(os: .linux, cpuCount: 2, memoryBytes: 4 << 30), displayName: "desk"),
            RunningGuest(vmDirectory: "/x/lume/other-mac", spec: mac, displayName: "other-mac"),
            RunningGuest(vmDirectory: "process 7", spec: GuestSpec(os: .other, cpuCount: 2, memoryBytes: 4 << 30))
        ])
        let check = try await world.result("layout", "check")
        XCTAssertEqual(try running(check), ["desk": "linux", "other-mac": "darwin", "process 7": "other"])
        XCTAssertEqual(try seats(check), ["other-mac"])
        XCTAssertNil(check["guestsUnknownReason"])
        let plan = try await world.result("layout", "plan", "--dry-run")
        XCTAssertEqual(try seats(plan).filter { $0 == "other-mac" }, ["other-mac"])
    }

    /// A launcher VM and its guest are one VM, matched by name or, on macOS, by size.
    func testAGuestALauncherVMRunsIsNotCountedAgain() async throws {
        for guestName in ["example-vm", "renamed-in-its-tool"] {
            let world = emptyLibraryWorld()
            world.launcher.add(.example(), status: "running (pid 1)")
            var launcher = LauncherMachine.example()
            launcher.os = .macOS
            try await world.manualMachines.addLauncher(launcher)
            let spec = GuestSpec(os: .macOS, cpuCount: launcher.cpuCount, memoryBytes: launcher.memoryBytes)
            world.capacityHost.guests = .known([RunningGuest(vmDirectory: "/x/lume/\(guestName)", spec: spec, displayName: guestName)])
            let check = try await world.result("layout", "check")
            XCTAssertEqual(try running(check), ["example-vm": "darwin"], guestName)
            XCTAssertEqual(try seats(check), ["example-vm"], guestName)
        }
    }

    func testSaysWhyWhenTheRunningGuestsCannotBeRead() async throws {
        let world = emptyLibraryWorld()
        world.capacityHost.guests = .unknown("the CPU and memory of the Docker virtual machine in process 9 could not be read")
        let check = try await world.result("layout", "check")
        XCTAssertEqual(check["guestsUnknownReason"] as? String, "the CPU and memory of the Docker virtual machine in process 9 could not be read")
        let plan = try await world.result("layout", "plan", "--dry-run")
        XCTAssertTrue((plan["notes"] as? [String] ?? []).contains { $0.contains("Docker") }, "\(plan["notes"] ?? "")")
    }

    private func emptyLibraryWorld() -> World {
        let world = World()
        world.host.libraries[world.selectedLibrary] = [:]
        return world
    }

    private func running(_ result: [String: Any]) throws -> [String: String] {
        let places = try XCTUnwrap(result["places"] as? [[String: Any]]).filter { $0["where"] as? String == "vm" && $0["state"] as? String == "running" }
        return Dictionary(uniqueKeysWithValues: places.map { ($0["name"] as? String ?? "", $0["system"] as? String ?? "") })
    }

    private func seats(_ result: [String: Any]) throws -> [String] {
        try XCTUnwrap((result["macOS"] as? [String: Any])?["holders"] as? [String])
    }
}
