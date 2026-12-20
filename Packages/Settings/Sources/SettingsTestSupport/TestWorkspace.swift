import Foundation

public enum TestWorkspace {
    private static let lifetime = Pipe()
    private static let cleaner = Process()

    // Use a short path for Unix sockets. A pipe reaches EOF even on SIGKILL, when XCTest cannot run teardown.
    public static let directory: URL = {
        let process = ProcessInfo.processInfo
        let run = process.environment["TARTELET_TEST_RUN"].flatMap(UUID.init(uuidString:)) ?? UUID()
        let root = URL(fileURLWithPath: "/tmp/tartelet-tests-\(run.uuidString)-\(process.processIdentifier)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        } catch {
            fatalError("Cannot prepare test workspace: \(error)")
        }
        cleaner.executableURL = URL(fileURLWithPath: "/bin/sh")
        cleaner.arguments = ["-c", #"read -r line || exec /bin/rm -rf -- "$1""#, "cleanup", root.path]
        cleaner.standardInput = lifetime
        cleaner.standardOutput = FileHandle.nullDevice
        cleaner.standardError = FileHandle.nullDevice
        do {
            try cleaner.run()
        } catch {
            try? FileManager.default.removeItem(at: root)
            fatalError("Cannot start test cleanup: \(error)")
        }
        atexit {
            try? lifetime.fileHandleForWriting.close()
            cleaner.waitUntilExit()
        }
        return root
    }()

    // An absolute suite name keeps the backing plist out of the account's preferences.
    public static func suiteName(_ name: String) -> String {
        directory.appending(path: "\(name)-\(UUID().uuidString)").path
    }
}
