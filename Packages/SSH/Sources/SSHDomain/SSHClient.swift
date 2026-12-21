import Foundation

public struct SSHAuthenticationError: LocalizedError {
    public init() {}
    public var errorDescription: String? { "SSH authentication failed." }
}

public protocol SSHClient {
    associatedtype SSHConnectionType: SSHConnection
    func connect(host: String, username: String, password: String) async throws -> SSHConnectionType
}
