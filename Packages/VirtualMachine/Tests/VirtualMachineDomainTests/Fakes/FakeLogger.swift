import Foundation
import LoggingDomain

final class FakeLogger: Logger {
    private let lock = NSLock()
    private var storedMessages: [String] = []

    var messages: [String] {
        lock.withLock { storedMessages }
    }

    func info(_ message: String) {
        lock.withLock { storedMessages.append(message) }
    }

    func error(_ message: String) {
        lock.withLock { storedMessages.append(message) }
    }
}
