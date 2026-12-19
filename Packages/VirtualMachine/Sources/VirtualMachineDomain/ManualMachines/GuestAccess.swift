import Foundation

/// Why a guest address or readiness check could not finish.
public struct GuestAccessError: LocalizedError, Equatable {
    public enum Code: String, CaseIterable, Sendable {
        case notFound
        case ambiguous
        case notRunning
        case missing
        case libraryUnavailable
        /// A launcher VM that runs no Tart machine Tartelet can reach.
        case noRoute
        /// The VM is running, but Tart has no address for it yet.
        case noAddress
        case missingSSHCredentials
        case timedOut
        case tart
    }

    public var code: Code
    public var message: String

    public init(_ code: Code, _ message: String) {
        self.code = code
        self.message = message
    }

    public var errorDescription: String? {
        message
    }
}
