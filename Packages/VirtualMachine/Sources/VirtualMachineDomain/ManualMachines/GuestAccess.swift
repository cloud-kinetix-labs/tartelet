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

/// The address and system of the Tart machine Tartelet can SSH into for a listed VM.
public struct GuestSSHTarget: Equatable, Sendable {
    public var address: String
    public var os: GuestOS

    public init(address: String, os: GuestOS) {
        self.address = address
        self.os = os
    }
}
