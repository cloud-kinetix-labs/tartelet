import ControlClient
import ControlData
import ControlProtocol
import Darwin
import Foundation
import LoggingDomain
import XCTest

/// Standard input on the control socket, end to end: the real server on a temporary path and the real command, with a
/// handler that writes down what reached the app.
final class StandardInputSocketTests: XCTestCase {
    private var path = ""
    private var servers: [ControlServer] = []

    override func setUp() {
        super.setUp()
        path = "\(testDirectory.path)/tt-input-\(UUID().uuidString.prefix(8)).sock"
    }

    override func tearDown() {
        servers.forEach { $0.stop() }
        servers = []
        unlink(path)
        super.tearDown()
    }

    private func server(
        inputTimeout: Duration = .seconds(60), handle: @escaping ControlServer.Handler
    ) -> ControlServer {
        let server = ControlServer(socketPath: path, logger: SilentLogger(), inputTimeout: inputTimeout, handle: handle)
        servers.append(server)
        return server
    }

    private func client() -> ControlClient {
        ControlClient(socketPath: path, version: .init(version: "1.0", build: "7"), timeout: .seconds(10))
    }

    private func json(_ text: String) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
    }

    private func connectAndSend(_ request: ControlRequest) throws -> Int32 {
        let fd = UnixSocket.make()
        XCTAssertNil(UnixSocket.connect(fd, to: path))
        XCTAssertTrue(UnixSocket.writeAll(fd, ControlJSON.line(request)))
        return fd
    }

    /// The reply to a request sent raw, read after its writer gave up the sending side, or after the app had enough.
    private func answer(to fd: Int32) throws -> [String: Any] {
        _ = shutdown(fd, SHUT_WR)
        guard case let .complete(data) = UnixSocket.read(fd, until: .now.advanced(by: .seconds(5)), limit: 1 << 20), !data.isEmpty else {
            close(fd)
            XCTFail("the server answers and closes")
            return [:]
        }
        close(fd)
        return try json(String(decoding: data, as: UTF8.self))
    }

    private func waitUntil(_ what: String, timeout: Duration = .seconds(5), _ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: timeout)
        while !condition() {
            guard ContinuousClock.now < deadline else {
                return XCTFail("Timed out waiting until \(what)")
            }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    // MARK: standard input

    func testARequestCarriesTheCommandsStandardInputToTheApp() async throws {
        let seen = Held()
        XCTAssertEqual(server(handle: { request in
            seen.data = request.standardInput
            return ControlJSON.line(ControlReply(app: nil, result: ["read": request.readsStandardInput]))
        }).start(), .listening)
        var piped = client()
        piped.standardInput = { Data("first\nsecond\0byte".utf8) }
        let result = await Task.detached { piped.run(["vm", "exec", "qa-1", "--", "cat"]) }.value
        XCTAssertEqual(result.exit, 0, result.stderr)
        XCTAssertEqual(seen.data, Data("first\nsecond\0byte".utf8), "the input arrives whole, a NUL included")
        let reply = try json(result.stdout)
        XCTAssertEqual((reply["result"] as? [String: Any])?["read"] as? Bool, true)
        XCTAssertFalse(result.stdout.contains("second"), "the input is never in the reply unless the command prints it")

        var terminal = client()
        terminal.standardInput = { nil }
        _ = await Task.detached { terminal.run(["vm", "exec", "qa-1", "--", "cat"]) }.value
        XCTAssertEqual(seen.data, Data(), "a terminal is left alone and sends nothing")
    }

    func testStandardInputTooLargeIsRefusedByTheCommandAndByTheApp() async throws {
        let ran = Flag()
        XCTAssertEqual(server(handle: { _ in
            ran.raise()
            return ControlJSON.line(ControlReply(app: nil, result: Empty()))
        }).start(), .listening)
        var tooMuch = client()
        tooMuch.standardInput = { Data(repeating: 1, count: ControlRequest.maximumStandardInputBytes + 1) }
        let result = await Task.detached { tooMuch.run(["vm", "exec", "qa-1", "--", "cat"]) }.value
        XCTAssertEqual(result.exit, 1)
        XCTAssertEqual((try json(result.stdout)["error"] as? [String: Any])?["code"] as? String, "stdinTooLarge")
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertFalse(ran.isRaised, "an input too large to carry is not sent at all")

        // Heard by an app that only listens: not even the request line reaches it before the command refuses.
        let earPath = path + ".ear"
        defer { unlink(earPath) }
        let ear = UnixSocket.make()
        defer { close(ear) }
        XCTAssertEqual(UnixSocket.withAddress(earPath) { Darwin.bind(ear, $0, $1) }, 0)
        XCTAssertEqual(listen(ear, 1), 0)
        var deaf = ControlClient(socketPath: earPath, version: .init(version: "1.0", build: "7"), timeout: .seconds(10))
        deaf.standardInput = { Data(repeating: 1, count: ControlRequest.maximumStandardInputBytes + 1) }
        let asking = Task.detached { deaf.run(["vm", "exec", "qa-1", "--", "cat"]) }
        let heard = accept(ear, nil, nil)
        guard case let .complete(arrived) = UnixSocket.read(heard, until: .now.advanced(by: .seconds(30)), limit: 2 << 20) else {
            close(heard)
            return XCTFail("the command closes its connection")
        }
        close(heard)
        _ = await asking.value
        XCTAssertEqual(arrived, Data(), "nothing was written to the app")

        // The app keeps its own limit, for a command that sends more than it read.
        let fd = try connectAndSend(ControlRequest(argv: ["vm", "exec", "qa-1", "--", "cat"], readsStandardInput: true))
        XCTAssertTrue(UnixSocket.writeAll(fd, Data(repeating: 1, count: ControlRequest.maximumStandardInputBytes + 1)))
        let reply = try answer(to: fd)
        XCTAssertEqual(reply["exit"] as? Int, 1)
        XCTAssertEqual((reply["error"] as? [String: Any])?["code"] as? String, "stdinTooLarge")
        XCTAssertFalse(ran.isRaised)
    }

    func testInputThatNeverEndsIsGivenUpOnAndNothingRuns() async throws {
        let ran = Flag()
        let slow = ControlServer(socketPath: path, logger: SilentLogger(), inputTimeout: .milliseconds(200), handle: { _ in
            ran.raise()
            return ControlJSON.line(ControlReply(app: nil, result: Empty()))
        })
        servers.append(slow)
        XCTAssertEqual(slow.start(), .listening)
        let fd = try connectAndSend(ControlRequest(argv: ["vm", "exec", "qa-1", "--", "cat"], readsStandardInput: true))
        XCTAssertTrue(UnixSocket.writeAll(fd, Data("half".utf8)))
        // The sending side stays open: the input has not ended.
        guard case let .complete(data) = UnixSocket.read(fd, until: .now.advanced(by: .seconds(5)), limit: 1 << 16), !data.isEmpty else {
            close(fd)
            return XCTFail("the app gives up on input that never ends")
        }
        close(fd)
        let reply = try json(String(decoding: data, as: UTF8.self))
        XCTAssertEqual(reply["exit"] as? Int, 75)
        XCTAssertEqual((reply["error"] as? [String: Any])?["code"] as? String, "stdinTimeout")
        XCTAssertFalse(ran.isRaised)
    }

    func testACommandThatGoesAwayBeforeItsInputEndsRunsNothing() async throws {
        let ran = Flag()
        XCTAssertEqual(server(handle: { _ in
            ran.raise()
            return ControlJSON.line(ControlReply(app: nil, result: Empty()))
        }).start(), .listening)
        let fd = try connectAndSend(ControlRequest(argv: ["vm", "start", "desk"], readsStandardInput: true))
        XCTAssertTrue(UnixSocket.writeAll(fd, Data("half of a secret".utf8)))
        close(fd)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertFalse(ran.isRaised, "input cut off by a command that left is not a whole input")
    }

    func testACommandThatLeavesAfterItsInputIsStillHeard() async throws {
        let started = Flag()
        let sawCancellation = Flag()
        let waitForCancellation: ControlServer.Handler = { _ in
            started.raise()
            for _ in 0 ..< 500 where !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(10))
            }
            if Task.isCancelled {
                sawCancellation.raise()
            }
            return ControlJSON.line(ControlReply(app: nil, result: Empty()))
        }
        XCTAssertEqual(server(handle: waitForCancellation).start(), .listening)
        let fd = try connectAndSend(ControlRequest(argv: ["vm", "exec", "desk", "--", "sleep", "60"], readsStandardInput: true))
        XCTAssertTrue(UnixSocket.writeAll(fd, Data("input".utf8)))
        XCTAssertEqual(shutdown(fd, SHUT_WR), 0, "the end of the input says the request may run")
        try await waitUntil("the handler started") { started.isRaised }
        close(fd)
        try await waitUntil("the handler is cancelled once the command went away", timeout: .seconds(3)) { sawCancellation.isRaised }
    }

    /// An agent's shell hands down a socket for standard input that never ends: reading it would wait for good, as a
    /// terminal would. Only a pipe or a file, which have an end, are passed on.
    func testOnlyAPipeOrAFileIsReadAsStandardInput() throws {
        var ends: [Int32] = [0, 0]
        XCTAssertEqual(pipe(&ends), 0)
        var writer = ends[1]
        defer { close(ends[0]); if writer >= 0 { close(writer) } }
        XCTAssertTrue(ControlClient.carriesInput(ends[0]))
        let null = open("/dev/null", O_RDONLY)
        defer { close(null) }
        XCTAssertFalse(ControlClient.carriesInput(null))
        var sockets: [Int32] = [0, 0]
        XCTAssertEqual(socketpair(AF_UNIX, SOCK_STREAM, 0, &sockets), 0)
        defer { close(sockets[0]); close(sockets[1]) }
        XCTAssertFalse(ControlClient.carriesInput(sockets[0]), "a socket may never end")

        // The command's own standard input is a pipe here, with something in it.
        let saved = dup(STDIN_FILENO)
        defer { dup2(saved, STDIN_FILENO); close(saved) }
        XCTAssertEqual(dup2(ends[0], STDIN_FILENO), STDIN_FILENO)
        XCTAssertTrue(UnixSocket.writeAll(writer, Data("piped in".utf8)))
        close(writer)
        writer = -1
        XCTAssertEqual(try ControlClient.pipedStandardInput(), Data("piped in".utf8), "read to its end")
        XCTAssertEqual(try ControlClient.pipedStandardInput(), Data(), "and then empty, as at an end")
        XCTAssertEqual(dup2(null, STDIN_FILENO), STDIN_FILENO)
        XCTAssertNil(try ControlClient.pipedStandardInput(), "a character device, /dev/null here, is not read")
    }

    func testAnOldAppThatKnowsNoExecStillAnswersACommandWithInput() async throws {
        let old: ControlServer.Handler = { request in
            ControlJSON.failure(.usage, code: "usage", message: "\(request.argv.prefix(2).joined(separator: " ")) is not answered by this app")
        }
        XCTAssertEqual(server(handle: old).start(), .listening)
        var piped = client()
        piped.standardInput = { Data(repeating: 7, count: 300_000) }
        let result = await Task.detached { piped.run(["vm", "exec", "qa-1", "--", "cat"]) }.value
        XCTAssertEqual(result.exit, 2)
        XCTAssertEqual(result.stderr, "vm exec is not answered by this app\n", "the app closes before the input arrives, and its answer still comes through")
    }
}

private final class Held: @unchecked Sendable {
    private let lock = NSLock()
    private var stored = Data()

    var data: Data {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}

private final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var raised = false

    var isRaised: Bool {
        lock.withLock { raised }
    }

    func raise() {
        lock.withLock { raised = true }
    }
}
