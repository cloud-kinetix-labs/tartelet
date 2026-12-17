import Foundation
import SSHDomain
@testable import VirtualMachineDomain
import XCTest

final class SSHConnectingVirtualMachineTests: XCTestCase {
    func testSetupFailureAfterConnectingIsNotReportedAsAFailedConnection() async {
        let logger = FakeLogger()
        let connection = RecordingConnection()
        let virtualMachine = makeVirtualMachine(
            logger: logger,
            client: ConnectingClient(result: .success(connection)),
            handler: FailingHandler()
        )

        do {
            try await virtualMachine.start()
            XCTFail("Expected the start to fail")
        } catch {
            XCTAssertEqual(
                error.localizedDescription,
                "Failed setting up the virtual machine after connecting over SSH: \(FailingHandler.Failure().localizedDescription)"
            )
        }
        XCTAssertFalse(logger.messages.contains { $0.contains("Could not connect") }, "\(logger.messages)")
        XCTAssertTrue(logger.messages.contains { $0.contains("guest-1") && $0.contains("could not be set up") }, "\(logger.messages)")
        XCTAssertTrue(connection.isClosed, "A connection whose setup failed must still be closed")
    }

    func testConnectionFailureIsStillReportedAsOne() async {
        let logger = FakeLogger()
        let virtualMachine = makeVirtualMachine(
            logger: logger,
            client: ConnectingClient(result: .failure(ConnectingClient.Refused())),
            handler: FailingHandler()
        )

        do {
            try await virtualMachine.start()
            XCTFail("Expected the start to fail")
        } catch {
            XCTAssertTrue(error.localizedDescription.hasPrefix("Failed establishing SSH connection"), error.localizedDescription)
        }
        XCTAssertTrue(logger.messages.contains { $0.contains("Could not connect to the virtual machine over SSH") }, "\(logger.messages)")
    }
}

private extension SSHConnectingVirtualMachineTests {
    func makeVirtualMachine(
        logger: FakeLogger,
        client: ConnectingClient,
        handler: VirtualMachineSSHConnectionHandler
    ) -> SSHConnectingVirtualMachine<ConnectingClient> {
        SSHConnectingVirtualMachine(
            logger: logger,
            virtualMachine: RunsUntilCancelled(),
            sshClient: VirtualMachineSSHClient(
                logger: logger,
                client: client,
                ipAddressReader: FixedAddress(),
                credentialsStore: FixedCredentials(),
                connectionHandler: handler
            )
        )
    }
}

private final class RecordingConnection: SSHConnection, @unchecked Sendable {
    private let lock = NSLock()
    private var closed = false

    var isClosed: Bool {
        lock.withLock { closed }
    }

    func executeCommand(_ command: String) async throws {}

    func executeCommandReturningOutput(_ command: String, maximumOutputSize: Int) async throws -> String {
        ""
    }

    func close() async throws {
        lock.withLock { closed = true }
    }
}

private struct ConnectingClient: SSHClient {
    struct Refused: LocalizedError {
        var errorDescription: String? { "Connection refused" }
    }

    let result: Result<RecordingConnection, Error>

    func connect(host: String, username: String, password: String) async throws -> RecordingConnection {
        try result.get()
    }
}

private struct FailingHandler: VirtualMachineSSHConnectionHandler {
    struct Failure: LocalizedError {
        var errorDescription: String? { "The runner download URL could not be fetched" }
    }

    func didConnect(to virtualMachine: VirtualMachine, through connection: SSHConnection) async throws {
        throw Failure()
    }
}

private struct RunsUntilCancelled: VirtualMachine {
    let name = "guest-1"
    let canStart = true

    func start() async throws {
        while true {
            try await Task.sleep(for: .seconds(60))
        }
    }

    func clone(named newName: String) async throws -> VirtualMachine {
        self
    }

    func delete() async throws {}

    func getIPAddress() async throws -> String {
        "192.0.2.10"
    }
}

private struct FixedAddress: VirtualMachineIPAddressReader {
    func readIPAddress(of virtualMachine: VirtualMachine) async throws -> String {
        "192.0.2.10"
    }
}

private final class FixedCredentials: VirtualMachineSSHCredentialsStore {
    let username: String? = "runner"
    let password: String? = "fixture"

    func setUsername(_ username: String?) {}
    func setPassword(_ password: String?) {}
}
