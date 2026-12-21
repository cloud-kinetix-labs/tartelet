import Foundation
import XCTest

/// A released test world must not leave its hosts file, ops folder, or preference suite behind.
@MainActor
final class WorldCleanupTests: XCTestCase {
    private static let deadline: TimeInterval = 30
    private static let stableFor: TimeInterval = 2

    func testReleasingAWorldRemovesItsHostsFileOpsFolderAndPreferences() async throws {
        var plist = URL(fileURLWithPath: "/")
        var hosts = URL(fileURLWithPath: "/")
        var ops = URL(fileURLWithPath: "/")
        var replacement: URL?
        do {
            let world = World()
            plist = URL(fileURLWithPath: world.suiteName + ".plist")
            XCTAssertEqual(plist.deletingLastPathComponent().path, testDirectory.path)
            hosts = world.fleetHostsURL
            ops = world.opsFolder
            world.configurePoolsReady()
            let moved = testDirectory
                .appending(path: "ControlTests-hosts-moved-\(UUID().uuidString).json")
            try Data(#"{"hosts":{}}"#.utf8).write(to: moved)
            world.fleetHostsURL = moved
            replacement = moved

            let held = await settle(until: Self.deadline, stableFor: 0) {
                world.defaults.synchronize()
                return Self.preferenceKeys(at: plist) > 0 ? [] : ["suite never held preferences"]
            }
            XCTAssertEqual(held, [], "the leak check below would pass vacuously")
        }
        defer {
            if let replacement {
                try? FileManager.default.removeItem(at: replacement)
            }
        }

        // A late preferences flush may recreate an empty plist inside the still-live workspace.
        if !FileManager.default.fileExists(atPath: plist.path) {
            try PropertyListSerialization.data(fromPropertyList: [:], format: .binary, options: 0).write(to: plist)
        }
        let stayed = await settle(until: Self.deadline, stableFor: Self.stableFor) {
            var stayed: [String] = []
            if FileManager.default.fileExists(atPath: hosts.path) { stayed.append("original hosts file stayed") }
            if FileManager.default.fileExists(atPath: ops.path) { stayed.append("ops folder stayed") }
            if Self.preferenceKeys(at: plist) > 0 { stayed.append("preference keys stayed") }
            if let replacement, FileManager.default.fileExists(atPath: replacement.path) {
                stayed.append("moved hosts file stayed")
            }
            return stayed
        }
        for name in stayed {
            XCTFail(name)
        }
    }

    /// Repeats `check` until it reports nothing for `stableFor` seconds in a row, or returns what it last reported at the deadline.
    private func settle(until deadline: TimeInterval, stableFor: TimeInterval, _ check: () -> [String]) async -> [String] {
        let start = Date()
        var cleanSince: Date?
        while true {
            let found = check()
            let now = Date()
            if found.isEmpty {
                let since = cleanSince ?? now
                cleanSince = since
                if now.timeIntervalSince(since) >= stableFor {
                    return []
                }
            } else {
                cleanSince = nil
            }
            if now.timeIntervalSince(start) >= deadline {
                return found
            }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
    }

    private static func preferenceKeys(at plist: URL) -> Int {
        guard let data = try? Data(contentsOf: plist) else {
            return FileManager.default.fileExists(atPath: plist.path) ? 1 : 0
        }
        let dictionary = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any]
        return dictionary?.count ?? 1
    }
}
