import Foundation
import SSHDomain
@testable import VirtualMachineDomain
import XCTest

final class SSHConnectingVirtualMachineTests: XCTestCase {
    func testSSHConnectsWhenGuestAnswersOnFourthAttempt() async throws {
        let connection = RecordingConnection()
        let client = RetryingClient { attempt in
            guard attempt >= 4 else { throw ConnectingClient.Refused() }
            return connection
        }
        let clock = RetryClock()
        let logger = FakeLogger()
        let ssh = makeSSHClient(client, clock: clock, logger: logger)
        let result = try await ssh.connect(to: RunsUntilCancelled())
        XCTAssertTrue(result === connection)
        XCTAssertEqual(clock.elapsed, .seconds(6))
        XCTAssertTrue(logger.messages.contains { $0.contains("elapsed 6.0 seconds, attempts 4") })
        let attempts = await client.attempts
        XCTAssertEqual(attempts, 4)
    }

    func testSSHStopsAtTwoMinuteDeadline() async {
        let client = RetryingClient { _ in throw ConnectingClient.Refused() }
        let clock = RetryClock()
        let ssh = makeSSHClient(client, clock: clock)
        do {
            _ = try await ssh.connect(to: RunsUntilCancelled())
            XCTFail("Expected the connection to time out")
        } catch {
            XCTAssertEqual(error.localizedDescription, "Failed establishing connection to virtual machine after retrying a number of times.")
        }
        let attempts = await client.attempts
        XCTAssertEqual(attempts, 60)
        XCTAssertEqual(clock.elapsed, .seconds(120))
    }

    func testSSHAttemptTimeCountsAgainstDeadline() async {
        let clock = RetryClock()
        let client = RetryingClient { _ in
            clock.elapsed += .milliseconds(58_500)
            throw ConnectingClient.Refused()
        }
        let ssh = makeSSHClient(client, clock: clock)
        do {
            _ = try await ssh.connect(to: RunsUntilCancelled())
            XCTFail("Expected the connection to time out")
        } catch {
            XCTAssertEqual(clock.elapsed, .seconds(120))
        }
        let attempts = await client.attempts
        XCTAssertEqual(attempts, 2)
    }

    func testSSHStalledHandshakeRetriesBeforeOverallDeadline() async throws {
        let connection = RecordingConnection()
        let client = RetryingClient { attempt in
            if attempt == 1 {
                try await Task.sleep(for: .seconds(30))
            }
            return connection
        }
        var ssh = makeSSHClient(client)
        ssh.now = { .now }
        ssh.timeout = .seconds(3)
        ssh.attemptTimeout = .milliseconds(150)
        let result = try await ssh.connect(to: RunsUntilCancelled())
        XCTAssertTrue(result === connection)
        let attempts = await client.attempts
        XCTAssertEqual(attempts, 2)
    }

    func testSSHDeadlineInterruptsPendingHandshake() async {
        let client = RetryingClient { _ in
            try await Task.sleep(for: .seconds(5))
            return RecordingConnection()
        }
        var ssh = makeSSHClient(client)
        ssh.now = { .now }
        ssh.timeout = .milliseconds(100)
        let start = ContinuousClock.now
        do {
            _ = try await ssh.connect(to: RunsUntilCancelled())
            XCTFail("Expected the connection to time out")
        } catch {
            XCTAssertEqual(error.localizedDescription, "Failed establishing connection to virtual machine after retrying a number of times.")
        }
        XCTAssertLessThan(ContinuousClock.now - start, .seconds(3))
    }

    func testSSHCancellationReleasesCallerBeforeHandshakeFinishes() async {
        let (pending, signal) = AsyncStream<CheckedContinuation<RecordingConnection, Never>>.makeStream()
        let client = RetryingClient { _ in
            await withCheckedContinuation { signal.yield($0) }
        }
        let ssh = makeSSHClient(client)
        let cancelled = expectation(description: "Stopped waiting for the handshake")
        let task = Task {
            do {
                _ = try await ssh.connect(to: RunsUntilCancelled())
                XCTFail("Expected cancellation")
            } catch is CancellationError {
                cancelled.fulfill()
            } catch {
                XCTFail("Unexpected error: \(error)")
            }
        }
        var iterator = pending.makeAsyncIterator()
        let handshake = await iterator.next()
        task.cancel()
        await fulfillment(of: [cancelled], timeout: 2)
        let closed = expectation(description: "Closed the late connection")
        let connection = RecordingConnection()
        connection.onClose = { closed.fulfill() }
        handshake?.resume(returning: connection)
        await fulfillment(of: [closed], timeout: 2)
    }

    func testSSHAuthenticationFailureIsNotRetried() async {
        let client = RetryingClient { _ in throw SSHAuthenticationError() }
        let ssh = makeSSHClient(client)
        do {
            _ = try await ssh.connect(to: RunsUntilCancelled())
            XCTFail("Expected authentication failure")
        } catch {
            XCTAssertTrue(error is SSHAuthenticationError)
        }
        let attempts = await client.attempts
        XCTAssertEqual(attempts, 1)
    }

    func testSSHCancellationStopsRetries() async {
        let client = RetryingClient { _ in throw CancellationError() }
        let ssh = makeSSHClient(client)
        do {
            _ = try await ssh.connect(to: RunsUntilCancelled())
            XCTFail("Expected cancellation")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
        let attempts = await client.attempts
        XCTAssertEqual(attempts, 1)
    }

    func testPostBootFailureNamesScriptAndExitCodeAndStopsSetup() async {
        let connection = RecordingConnection()
        connection.commandFailure = CommandFailure(exitCode: 37)
        let logger = FakeLogger()
        let virtualMachine = makeVirtualMachine(
            logger: logger,
            client: ConnectingClient(result: .success(connection)),
            handler: CompositeVirtualMachineSSHConnectionHandler([PostBootScriptSSHConnectionHandler(), FailingHandler()])
        )

        do {
            try await virtualMachine.start()
            XCTFail("Expected post-boot failure")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("~/.tartelet/post-boot.sh exited with code 37"))
        }
        XCTAssertTrue(logger.messages.contains { $0.contains("~/.tartelet/post-boot.sh exited with code 37") })
        XCTAssertTrue(connection.isClosed)
    }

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
    func makeSSHClient<Client: SSHClient>(
        _ client: Client,
        clock: RetryClock = RetryClock(),
        logger: FakeLogger = FakeLogger(),
        handler: VirtualMachineSSHConnectionHandler = SuccessfulHandler()
    ) -> VirtualMachineSSHClient<Client> {
        var ssh = VirtualMachineSSHClient(
            logger: logger,
            client: client,
            ipAddressReader: FixedAddress(),
            credentialsStore: FixedCredentials(),
            connectionHandler: handler
        )
        ssh.now = { clock.start + clock.elapsed }
        ssh.sleep = { clock.elapsed += $0 }
        return ssh
    }

    func makeVirtualMachine(
        logger: FakeLogger,
        client: ConnectingClient,
        handler: VirtualMachineSSHConnectionHandler
    ) -> SSHConnectingVirtualMachine<ConnectingClient> {
        SSHConnectingVirtualMachine(
            logger: logger,
            virtualMachine: RunsUntilCancelled(),
            sshClient: makeSSHClient(client, logger: logger, handler: handler)
        )
    }
}

private final class RetryClock {
    let start = ContinuousClock.now
    var elapsed = Duration.zero
}

private struct CommandFailure: SSHCommandFailure {
    let exitCode: Int
}

private final class RecordingConnection: SSHConnection, @unchecked Sendable {
    var commandFailure: CommandFailure?
    var onClose: (() -> Void)?
    private let lock = NSLock()
    private var closed = false

    var isClosed: Bool {
        lock.withLock { closed }
    }

    func executeCommand(_ command: String) async throws {
        if let commandFailure {
            throw commandFailure
        }
    }

    func executeCommandReturningOutput(_ command: String, maximumOutputSize: Int) async throws -> String {
        ""
    }

    func close() async throws {
        lock.withLock { closed = true }
        onClose?()
    }
}

private actor RetryingClient: SSHClient {
    private(set) var attempts = 0
    private let connect: (Int) async throws -> RecordingConnection

    init(_ connect: @escaping (Int) async throws -> RecordingConnection) {
        self.connect = connect
    }

    func connect(host: String, username: String, password: String) async throws -> RecordingConnection {
        attempts += 1
        return try await connect(attempts)
    }
}

private struct SuccessfulHandler: VirtualMachineSSHConnectionHandler {
    func didConnect(to virtualMachine: VirtualMachine, through connection: SSHConnection) async throws {}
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
