import ControlClient
import ControlData
import ControlProtocol
import Darwin
import Foundation
import XCTest

/// The socket's rules end to end: the real server on a temporary path and the real client.
final class ControlSocketTests: XCTestCase {
    private var path = ""
    private var servers: [ControlServer] = []

    override func setUp() {
        super.setUp()
        path = "/tmp/tt-\(UUID().uuidString.prefix(8)).sock"
    }

    override func tearDown() {
        servers.forEach { $0.stop() }
        servers = []
        unlink(path)
        super.tearDown()
    }

    private func server(
        requestTimeout: Duration = .seconds(5),
        peerUID: @escaping @Sendable (Int32) -> uid_t? = ControlServer.peerUID,
        handle: @escaping ControlServer.Handler = { request in
            ControlJSON.line(ControlReply(app: ControlAppInfo(version: "1.0", build: "7", pid: getpid()), result: ["argv": request.argv]))
        }
    ) -> ControlServer {
        let server = ControlServer(socketPath: path, logger: SilentLogger(), requestTimeout: requestTimeout, peerUID: peerUID, handle: handle)
        servers.append(server)
        return server
    }

    private func client(timeout: Duration = .seconds(10)) -> ControlClient {
        ControlClient(socketPath: path, version: .init(version: "1.0", build: "7"), timeout: timeout)
    }

    /// The command is another process in real use; here it runs off the main thread the app's handler needs.
    private func run(_ argv: String..., timeout: Duration = .seconds(10)) async -> ControlClientResult {
        let client = client(timeout: timeout)
        return await Task.detached { client.run(argv) }.value
    }

    private func json(_ text: String) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
    }

    func testARequestGetsOneJSONLineBackOnAnOwnerOnlySocket() async throws {
        XCTAssertEqual(server().start(), .listening)
        var status = stat()
        XCTAssertEqual(lstat(path, &status), 0)
        XCTAssertEqual(status.st_mode & 0o777, 0o600)

        let result = await run("vm", "list")
        XCTAssertEqual(result.exit, 0)
        XCTAssertEqual(result.stdout.filter { $0 == "\n" }.count, 1)
        XCTAssertEqual((try json(result.stdout)["result"] as? [String: [String]])?["argv"], ["vm", "list"])
    }

    func testTheAppsExitCodeIsTheCommandsExitCode() async throws {
        let refuse: ControlServer.Handler = { _ in
            ControlJSON.failure(.refused, code: "unavailable", message: "Host capacity could not be read")
        }
        XCTAssertEqual(server(handle: refuse).start(), .listening)
        let result = await run("capacity")
        XCTAssertEqual(result.exit, 1)
        XCTAssertEqual(result.stderr, "Host capacity could not be read\n")
    }

    func testWithTheAppClosedHelpAndVersionAnswerAndEverythingElseExits69() async throws {
        let help = await run("help")
        XCTAssertEqual(help.exit, 0)
        XCTAssertTrue(help.stdout.contains("Usage: tartelet <command>"))
        XCTAssertEqual(try json(help.stdout)["ok"] as? Bool, true)
        let capacityHelp = await run("capacity", "--help")
        let capacityHelpText = (try json(capacityHelp.stdout)["result"] as? [String: Any])?["text"] as? String ?? ""
        XCTAssertTrue(capacityHelpText.hasPrefix("Usage: tartelet capacity [--macos N] [--linux N]\n"), capacityHelp.stdout)

        let version = await run("version")
        XCTAssertEqual(version.exit, 0)
        let versions = try XCTUnwrap(try json(version.stdout)["result"] as? [String: Any])
        XCTAssertEqual((versions["cli"] as? [String: String])?["version"], "1.0")
        XCTAssertNil(versions["app"])
        XCTAssertTrue((versions["appProblem"] as? String)?.contains("not running") == true)

        let schema = await run("schema")
        XCTAssertEqual(try json(schema.stdout)["exit"] as? Int, 0)

        let status = await run("status")
        XCTAssertEqual(status.exit, 69)
        XCTAssertEqual((try json(status.stdout)["error"] as? [String: Any])?["code"] as? String, "not-running")
        XCTAssertTrue(status.stderr.contains("never launches it"))
    }

    func testVersionShowsBothSidesWhenTheAppRuns() async throws {
        XCTAssertEqual(server().start(), .listening)
        let version = await run("version")
        let versions = try XCTUnwrap(try json(version.stdout)["result"] as? [String: Any])
        XCTAssertEqual((versions["app"] as? [String: Any])?["build"] as? String, "7")
        XCTAssertNil(versions["appProblem"])
    }

    func testVersionReportsTheAppsErrorAsItsProblem() async throws {
        XCTAssertEqual(server(handle: { _ in ControlJSON.failure(.refused, code: "unavailable", message: "The app is shutting down") }).start(), .listening)
        let version = await run("version")
        XCTAssertEqual(version.exit, 0)
        let versions = try XCTUnwrap(try json(version.stdout)["result"] as? [String: Any])
        XCTAssertNil(versions["app"])
        XCTAssertEqual(versions["appProblem"] as? String, "The app is shutting down")
    }

    func testASocketThatCannotBeProbedIsNotRemoved() async throws {
        XCTAssertEqual(server().start(), .listening)
        var before = stat()
        XCTAssertEqual(lstat(path, &before), 0)
        XCTAssertEqual(chmod(path, 0), 0)
        defer { chmod(path, 0o600) }
        let probe = UnixSocket.make()
        XCTAssertEqual(UnixSocket.connect(probe, to: path), EACCES, "the probe fails for a reason other than nothing listening")
        close(probe)

        guard case .failed = server().start() else {
            return XCTFail("a socket that might still be live is neither replaced nor taken")
        }
        var after = stat()
        XCTAssertEqual(lstat(path, &after), 0)
        XCTAssertEqual(after.st_ino, before.st_ino)
        XCTAssertEqual(chmod(path, 0o600), 0)
        let result = await run("status")
        XCTAssertEqual(result.exit, 0, "the first copy still answers")
    }

    func testAnotherUsersConnectionIsRefused() async throws {
        let anotherUser: @Sendable (Int32) -> uid_t? = { _ in getuid() + 1 }
        XCTAssertEqual(server(peerUID: anotherUser).start(), .listening)
        let result = await run("status")
        XCTAssertEqual(result.exit, 77)
        XCTAssertEqual((try json(result.stdout)["error"] as? [String: Any])?["code"] as? String, "forbidden")
    }

    func testAStaleSocketIsReplacedAndALiveOneIsNeverStolen() async throws {
        let stale = UnixSocket.make()
        XCTAssertEqual(UnixSocket.withAddress(path) { Darwin.bind(stale, $0, $1) }, 0)
        close(stale)
        XCTAssertEqual(server().start(), .listening, "nothing answered, so the leftover file is replaced")
        let first = await run("status")
        XCTAssertEqual(first.exit, 0)

        let second = server()
        XCTAssertEqual(second.start(), .anotherInstanceAnswers)
        second.stop()
        let afterSecond = await run("status")
        XCTAssertEqual(afterSecond.exit, 0, "the second copy neither took nor removed the live socket")

        servers[0].stop()
        XCTAssertEqual(access(path, F_OK), -1, "quitting removes the socket")
        let afterQuit = await run("status")
        XCTAssertEqual(afterQuit.exit, 69)
    }

    func testARequestMustArriveWithinItsTimeout() async throws {
        XCTAssertEqual(server(requestTimeout: .milliseconds(200)).start(), .listening)
        let fd = UnixSocket.make()
        defer { close(fd) }
        XCTAssertNil(UnixSocket.connect(fd, to: path))
        guard case let .complete(data) = UnixSocket.read(fd, until: .now.advanced(by: .seconds(5)), limit: 1 << 12) else {
            return XCTFail("the server answers a silent connection and closes it")
        }
        let reply = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(reply["exit"] as? Int, 2)
    }

    func testASlowAnswerTimesOutNamingTheKeychain() async throws {
        let answerSlowly: ControlServer.Handler = { _ in
            try? await Task.sleep(for: .seconds(3))
            return ControlJSON.line(ControlReply(app: nil, result: Empty()))
        }
        XCTAssertEqual(server(handle: answerSlowly).start(), .listening)
        let result = await run("status", timeout: .milliseconds(300))
        XCTAssertEqual(result.exit, 75)
        XCTAssertTrue(result.stderr.contains("Keychain"))
        XCTAssertTrue(result.stderr.contains("may still complete"), "the app keeps working on a request the command stopped waiting for")
    }

    func testAHandlerIsCancelledWhenTheCommandHangsUp() async throws {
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
        let fd = try connectAndSend(["vm", "start", "desk"])
        try await waitUntil("the handler started") { started.isRaised }
        close(fd)
        try await waitUntil("the handler is cancelled once the command went away", timeout: .seconds(3)) { sawCancellation.isRaised }
    }

    func testARequestWhoseCommandGaveUpWhileTheAppWasBusyNeverRuns() async throws {
        let ran = Flag()
        XCTAssertEqual(server(handle: { _ in ran.raise()
            return ControlJSON.line(ControlReply(app: nil, result: Empty()))
        }).start(), .listening)
        let busy = Flag()
        let release = Flag()
        Task { @MainActor in
            busy.raise()
            while !release.isRaised {
                Thread.sleep(forTimeInterval: 0.01)
            }
        }
        try await waitUntil("the main actor is busy") { busy.isRaised }
        let fd = try connectAndSend(["vm", "start", "desk"])
        try await Task.sleep(for: .milliseconds(200))
        close(fd)
        try await Task.sleep(for: .milliseconds(300))
        release.raise()
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertFalse(ran.isRaised, "a request nobody waits for any more must not act when the app gets to it")
    }

    func testACommandThatClosesItsSendingSideStillGetsItsAnswer() async throws {
        let answerSlowly: ControlServer.Handler = { _ in
            try? await Task.sleep(for: .milliseconds(300))
            return ControlJSON.line(ControlReply(app: nil, result: Empty()))
        }
        XCTAssertEqual(server(handle: answerSlowly).start(), .listening)
        let fd = try connectAndSend(["status"])
        defer { close(fd) }
        XCTAssertEqual(shutdown(fd, SHUT_WR), 0)
        guard case let .complete(data) = UnixSocket.read(fd, until: .now.advanced(by: .seconds(5)), limit: 1 << 12), !data.isEmpty else {
            return XCTFail("a half-closed connection is not a command that went away")
        }
        XCTAssertEqual(try json(String(decoding: data, as: UTF8.self))["exit"] as? Int, 0)
    }

    func testACommandSendsNothingToASocketAnotherUserServes() async throws {
        let received = Flag()
        XCTAssertEqual(server(handle: { _ in received.raise()
            return ControlJSON.line(ControlReply(app: nil, result: Empty()))
        }).start(), .listening)
        var client = client()
        client.peerUID = { _ in getuid() + 1 }
        let result = client.run(["vm", "stop", "desk"])
        XCTAssertEqual(result.exit, 77)
        XCTAssertTrue(result.stderr.contains("another user"))
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertFalse(received.isRaised, "the request must not reach a server the command cannot vouch for")
    }

    func testAReplyToACommandThatNeverReadsIsGivenUpOn() async throws {
        let size = 8 << 20
        let big: ControlServer.Handler = { _ in Data(repeating: UInt8(ascii: "a"), count: size) + Data("\n".utf8) }
        let server = ControlServer(socketPath: path, logger: SilentLogger(), replyTimeout: .milliseconds(300), handle: big)
        servers.append(server)
        XCTAssertEqual(server.start(), .listening)
        let fd = try connectAndSend(["status"])
        defer { close(fd) }
        try await Task.sleep(for: .seconds(1))
        guard case let .complete(data) = UnixSocket.read(fd, until: .now.advanced(by: .seconds(10)), limit: 64 << 20) else {
            return XCTFail("the server closes a connection it could not write to")
        }
        XCTAssertLessThan(data.count, size, "the server stopped writing once the command had not read for longer than the limit")
    }

    func testAHandlerThatNeverFinishesIsGivenUpOnAndItsConnectionAnswered() async throws {
        let sawCancellation = Flag()
        let neverFinishes: ControlServer.Handler = { _ in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(10))
            }
            sawCancellation.raise()
            return Data()
        }
        let server = ControlServer(socketPath: path, logger: SilentLogger(), answerLimit: .milliseconds(300), handle: neverFinishes)
        servers.append(server)
        XCTAssertEqual(server.start(), .listening)
        let fd = try connectAndSend(["status"])
        defer { close(fd) }
        XCTAssertEqual(shutdown(fd, SHUT_WR), 0, "a half-closed command that keeps waiting must not pin the connection either")
        guard case let .complete(data) = UnixSocket.read(fd, until: .now.advanced(by: .seconds(5)), limit: 1 << 12) else {
            return XCTFail("the server answers a request it gave up on")
        }
        XCTAssertEqual((try json(String(decoding: data, as: UTF8.self))["error"] as? [String: Any])?["code"] as? String, "timedOut")
        try await waitUntil("the handler is cancelled", timeout: .seconds(3)) { sawCancellation.isRaised }
    }

    private func connectAndSend(_ argv: [String]) throws -> Int32 {
        let fd = UnixSocket.make()
        XCTAssertNil(UnixSocket.connect(fd, to: path))
        XCTAssertTrue(UnixSocket.writeAll(fd, ControlJSON.line(ControlRequest(argv: argv))))
        return fd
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

    func testTheCommandFindsTheSocketOfTheAppItShipsIn() async throws {
        let app = FileManager.default.temporaryDirectory.appending(path: "ControlTests-\(UUID().uuidString)/Copy.app")
        defer { try? FileManager.default.removeItem(at: app.deletingLastPathComponent()) }
        try FileManager.default.createDirectory(at: app.appending(path: "Contents/Helpers"), withIntermediateDirectories: true)
        let info: [String: Any] = ["CFBundleIdentifier": "dk.shape.Tartelet.copy", "CFBundleShortVersionString": "0.13.0", "CFBundleVersion": "5"]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: app.appending(path: "Contents/Info.plist"))
        XCTAssertTrue(FileManager.default.createFile(atPath: app.appending(path: "Contents/Helpers/tartelet").path(percentEncoded: false), contents: Data()))
        let link = app.deletingLastPathComponent().appending(path: "tartelet")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: app.appending(path: "Contents/Helpers/tartelet"))

        let bundled = ControlClient(environment: [:], executableURL: link)
        XCTAssertEqual(bundled.socketPath, ControlSocket.path(bundleIdentifier: "dk.shape.Tartelet.copy"))
        XCTAssertEqual(bundled.version, .init(version: "0.13.0", build: "5"))
        XCTAssertEqual(ControlClient(environment: [ControlSocket.environmentKey: path], executableURL: link).socketPath, path)
        XCTAssertEqual(
            ControlClient(environment: [:], executableURL: URL(fileURLWithPath: "/usr/local/bin/tartelet")).socketPath,
            ControlSocket.path(bundleIdentifier: "dk.shape.Tartelet")
        )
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
