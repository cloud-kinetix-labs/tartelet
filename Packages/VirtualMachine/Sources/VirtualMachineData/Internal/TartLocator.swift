import Foundation
import ShellDomain

enum TartLocatorError: LocalizedError {
    case notFound

    var errorDescription: String? {
        switch self {
        case .notFound:
            return "Tart could not be found"
        }
    }
}

struct TartLocator {
    let shell: Shell
    var candidates = ["/opt/homebrew/bin/tart", "/Applications/tart.app/Contents/MacOS/tart"]

    /// The first candidate that exists and answers `--version`. A shim whose target was removed exists but cannot run,
    /// so it must not hide a working Tart behind it. When none answers, the first that exists is returned and its
    /// own failure is what the caller reports.
    func locate() throws -> String {
        let existing = candidates.filter { FileManager.default.fileExists(atPath: $0) }
        guard let first = existing.first else {
            throw TartLocatorError.notFound
        }
        return existing.first(where: Self.answers) ?? first
    }

    private static let verified = VerifiedPaths()

    private static func answers(_ path: String) -> Bool {
        if verified.isRecent(path) {
            return true
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = ["--version"]
        process.environment = [:]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let finished = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in finished.signal() }
        guard (try? process.run()) != nil else {
            return false
        }
        guard finished.wait(timeout: .now() + 5) == .success else {
            process.terminate()
            return false
        }
        guard process.terminationStatus == 0 else {
            return false
        }
        verified.record(path)
        return true
    }
}

/// Paths that answered recently, so a busy host is not asked to run `tart --version` before every call.
private final class VerifiedPaths: @unchecked Sendable {
    private let lock = NSLock()
    private var until: [String: ContinuousClock.Instant] = [:]

    func isRecent(_ path: String) -> Bool {
        lock.withLock { until[path].map { ContinuousClock.now < $0 } ?? false }
    }

    func record(_ path: String) {
        lock.withLock { until[path] = ContinuousClock.now + .seconds(60) }
    }
}
