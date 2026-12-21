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
        cleaner.standardInput = lifetime
        do {
            try startCleaner(cleaner, at: root)
        } catch {
            try? FileManager.default.removeItem(at: root)
            fatalError("Cannot start test cleanup: \(error)")
        }
        atexit {
            try? lifetime.fileHandleForWriting.close()
            cleaner.waitUntilExit()
            guard FileManager.default.fileExists(atPath: directory.path) else {
                return
            }
            let fallback = Process()
            fallback.standardInput = FileHandle.nullDevice
            do {
                try startCleaner(fallback, at: directory)
                fallback.waitUntilExit()
            } catch {
                try? FileManager.default.removeItem(at: directory)
            }
        }
        return root
    }()

    private static func startCleaner(_ process: Process, at root: URL) throws {
        let script = """
        trap '' HUP INT TERM
        read -r line
        for delay in 0 0.1 0.5; do
            if [ "$delay" != 0 ]; then /bin/sleep "$delay"; fi
            [ -d "$1" ] && [ ! -L "$1" ] || exit 0
            /usr/bin/find -P "$1" -type d ! -perm -0200 -exec /bin/chmod -h u+w {} +
            /bin/rm -rf -- "$1" && exit 0
        done
        exit 1
        """
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", script, "cleanup", root.path]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
    }

    // An absolute suite name keeps the backing plist out of the account's preferences.
    public static func suiteName(_ name: String) -> String {
        directory.appending(path: "\(name)-\(UUID().uuidString)").path
    }
}
