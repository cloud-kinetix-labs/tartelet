import Foundation
import VirtualMachineData
import VirtualMachineDomain
import XCTest

/// Not a check: a Mac with slots to try the real `tartelet` command against, with no Tart and no VM. Skipped unless
/// TARTELET_SLOTS_PLAYGROUND names a socket path, which it then serves until a `stop` file appears beside it, at most
/// ten minutes. Point the command at it with TARTELET_CONTROL_SOCKET.
///
/// The simulated pool follows each new plan within a second: a job above the plan finishes, a free pool seat fills.
/// A `busy` file beside the socket makes the QA VM's stop command refuse, as a guest with an active session would.
@MainActor
final class SlotPlaygroundTests: XCTestCase {
    func testServeAPlaygroundMac() async throws {
        guard let socket = ProcessInfo.processInfo.environment["TARTELET_SLOTS_PLAYGROUND"], !socket.isEmpty else {
            throw XCTSkip("Set TARTELET_SLOTS_PLAYGROUND to a socket path to serve the playground")
        }
        let folder = URL(fileURLWithPath: socket).deletingLastPathComponent()
        let rig = try await SlotRig(socket: socket, retryAfter: 3)
        rig.startServer()
        defer { rig.stopServer() }
        try rig.report(applied: 0, running: 0)
        let deadline = Date().addingTimeInterval(600)
        var lastStep = Date.distantPast
        while !FileManager.default.fileExists(atPath: folder.appending(path: "stop").path(percentEncoded: false)), Date() < deadline {
            rig.world.clock = Date()
            let busy = FileManager.default.fileExists(atPath: folder.appending(path: "busy").path(percentEncoded: false))
            rig.qa.stopExit = busy ? 10 : 0
            rig.qa.stopStops = !busy
            rig.qa.stopOutput = busy ? "BUSY: a session is active in the guest" : ""
            if Date().timeIntervalSince(lastStep) >= 1 {
                lastStep = Date()
                try rig.poolFollowsThePlan()
            }
            await rig.world.slots.tick()
            try await Task.sleep(for: .milliseconds(200))
        }
    }
}
