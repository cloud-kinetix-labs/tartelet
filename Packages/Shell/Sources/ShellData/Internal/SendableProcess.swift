import Foundation

final class SendableProcess: @unchecked Sendable {
    let process: Process
    private let lock = NSLock()
    private var cancelled = false

    init(_ process: Process) {
        self.process = process
    }

    var isCancelled: Bool {
        lock.withLock { cancelled }
    }

    func cancel() {
        lock.withLock { cancelled = true }
        if process.isRunning {
            process.terminate()
        }
    }
}
