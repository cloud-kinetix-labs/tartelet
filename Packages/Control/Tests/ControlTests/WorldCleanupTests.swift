import Foundation
import XCTest

/// A released test world must not leave its hosts file, ops folder, or preference suite behind.
@MainActor
final class WorldCleanupTests: XCTestCase {
    func testReleasingAWorldRemovesItsHostsFileOpsFolderAndPreferences() async throws {
        var suite = ""
        var hosts = URL(fileURLWithPath: "/")
        var ops = URL(fileURLWithPath: "/")
        var replacement: URL?
        do {
            let world = World()
            suite = world.suiteName
            hosts = world.fleetHostsURL
            ops = world.opsFolder
            world.configurePoolsReady()
            let moved = FileManager.default.temporaryDirectory
                .appending(path: "ControlTests-hosts-moved-\(UUID().uuidString).json")
            try Data(#"{"hosts":{}}"#.utf8).write(to: moved)
            world.fleetHostsURL = moved
            replacement = moved
        }
        defer {
            if let replacement {
                try? FileManager.default.removeItem(at: replacement)
            }
        }

        let plist = FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "Library/Preferences/\(suite).plist")
        // cfprefsd can rewrite an empty suite after the world is released, so wait out that window.
        try await Task.sleep(nanoseconds: 3_000_000_000)

        XCTAssertFalse(FileManager.default.fileExists(atPath: hosts.path), "original hosts file stayed")
        XCTAssertFalse(FileManager.default.fileExists(atPath: ops.path), "ops folder stayed")
        XCTAssertFalse(FileManager.default.fileExists(atPath: plist.path), "preference suite stayed")
        if let replacement {
            XCTAssertFalse(FileManager.default.fileExists(atPath: replacement.path), "moved hosts file stayed")
        }
    }
}
