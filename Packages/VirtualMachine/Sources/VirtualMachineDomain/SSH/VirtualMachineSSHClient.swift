import Foundation
import LoggingDomain
import SSHDomain

private enum VirtualMachineSSHClientError: LocalizedError, CustomDebugStringConvertible {
    case missingSSHUsername
    case missingSSHPassword
    case attemptTimedOut
    case failedConnectingToVirtualMachineAfterRetries

    var errorDescription: String? {
        debugDescription
    }

    var debugDescription: String {
        switch self {
        case .missingSSHUsername:
            "The SSH username is not set in Tartelet's settings."
        case .missingSSHPassword:
            "The SSH password is not set in Tartelet's settings."
        case .attemptTimedOut:
            "The SSH connection attempt timed out."
        case .failedConnectingToVirtualMachineAfterRetries:
            "Failed establishing connection to virtual machine after retrying a number of times."
        }
    }
}

public struct VirtualMachineSSHClient<SSHClientType: SSHClient> {
    private let logger: Logger
    private let client: SSHClientType
    private let ipAddressReader: VirtualMachineIPAddressReader
    private let credentialsStore: VirtualMachineSSHCredentialsStore
    private let connectionHandler: VirtualMachineSSHConnectionHandler
    var timeout: Duration = .seconds(120)
    var attemptTimeout: Duration = .seconds(10)
    var now: () -> ContinuousClock.Instant = { .now }
    var sleep: (Duration) async throws -> Void = { try await Task.sleep(for: $0) }

    public init(
        logger: Logger,
        client: SSHClientType,
        ipAddressReader: VirtualMachineIPAddressReader,
        credentialsStore: VirtualMachineSSHCredentialsStore,
        connectionHandler: VirtualMachineSSHConnectionHandler
    ) {
        self.logger = logger
        self.client = client
        self.ipAddressReader = ipAddressReader
        self.credentialsStore = credentialsStore
        self.connectionHandler = connectionHandler
    }

    func connect(to virtualMachine: VirtualMachine) async throws -> SSHClientType.SSHConnectionType {
        try Task.checkCancellation()
        let ipAddress = try await getIPAddress(of: virtualMachine)
        let connection = try await connectToVirtualMachine(named: virtualMachine.name, on: ipAddress)
        do {
            try Task.checkCancellation()
            try await connectionHandler.didConnect(to: virtualMachine, through: connection)
        } catch {
            try? await connection.close()
            if error is CancellationError {
                throw error
            }
            throw VirtualMachineSetupError(underlyingError: error)
        }
        return connection
    }
}

/// The SSH connection was established, but setting up the guest through it failed.
struct VirtualMachineSetupError: Error {
    let underlyingError: Error
}

private extension VirtualMachineSSHClient {
    private func getIPAddress(of virtualMachine: VirtualMachine) async throws -> String {
        do {
            return try await ipAddressReader.readIPAddress(of: virtualMachine)
        } catch {
            logger.error(
                "Failed obtaining IP address of virtual machine named \(virtualMachine.name): "
                + error.localizedDescription
            )
            throw error
        }
    }

    private func connectToVirtualMachine(named name: String, on host: String) async throws -> SSHClientType.SSHConnectionType {
        try Task.checkCancellation()
        guard let username = credentialsStore.username else {
            throw VirtualMachineSSHClientError.missingSSHUsername
        }
        guard let password = credentialsStore.password else {
            throw VirtualMachineSSHClientError.missingSSHPassword
        }

        let start = now()
        let deadline = start + timeout
        var attempts = 0
        defer {
            logger.info("SSH wait for \(name): elapsed \(now() - start), attempts \(attempts).")
        }
        while now() < deadline {
            try Task.checkCancellation()
            attempts += 1
            do {
                let attemptDeadline = min(now() + attemptTimeout, deadline)
                return try await connect(host: host, username: username, password: password, deadline: attemptDeadline)
            } catch {
                try Task.checkCancellation()
                if error is CancellationError || error is SSHAuthenticationError {
                    throw error
                }
                logger.error("SSH attempt \(attempts) to \(name) on \(host) failed: \(error.localizedDescription)")
                let remaining = deadline - now()
                guard remaining > .zero else { break }
                try await sleep(min(.seconds(2), remaining))
            }
        }
        try Task.checkCancellation()
        throw VirtualMachineSSHClientError.failedConnectingToVirtualMachineAfterRetries
    }

    // A pending SSH handshake may ignore cancellation. Don't wait for it to finish or leave a late connection open.
    private func connect(
        host: String,
        username: String,
        password: String,
        deadline: ContinuousClock.Instant
    ) async throws -> SSHClientType.SSHConnectionType {
        let (results, continuation) = AsyncThrowingStream<SSHClientType.SSHConnectionType, Error>.makeStream()
        let work = Task {
            do {
                try Task.checkCancellation()
                let connection = try await client.connect(host: host, username: username, password: password)
                if case .terminated = continuation.yield(connection) {
                    try? await connection.close()
                }
            } catch {
                continuation.finish(throwing: error)
            }
        }
        let timer = Task {
            try await Task.sleep(until: deadline, clock: .continuous)
            continuation.finish()
        }
        defer {
            timer.cancel()
            work.cancel()
        }
        var iterator = results.makeAsyncIterator()
        guard let connection = try await iterator.next() else {
            try Task.checkCancellation()
            throw VirtualMachineSSHClientError.attemptTimedOut
        }
        guard now() < deadline else {
            try? await connection.close()
            throw VirtualMachineSSHClientError.attemptTimedOut
        }
        return connection
    }
}
