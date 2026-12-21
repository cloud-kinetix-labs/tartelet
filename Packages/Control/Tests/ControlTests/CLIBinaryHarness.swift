import ControlData
import ControlProtocol
import Darwin
import Foundation
import XCTest

/// End-to-end harness for the shipped `tartelet` binary.
///
/// Later tickets reuse this: point `TARTELET_CLI` at `Tartelet.app/Contents/Helpers/tartelet`, serve a
/// `ControlServer` on a short `/tmp` socket, set `TARTELET_CONTROL_SOCKET`, and call `run`. Every reply is
/// one JSON envelope; the process exit status is the envelope's `exit`.
struct CLIBinaryHarness {
    struct Reply {
        var arguments: [String]
        var exit: Int32
        var stdout: Data
        var stderrData: Data
        var stderr: String { String(bytes: stderrData, encoding: .utf8) ?? "" }
        var json: [String: Any]

        var lines: [[String: Any]] {
            stdoutText.split(separator: "\n", omittingEmptySubsequences: true).compactMap {
                (try? JSONSerialization.jsonObject(with: Data($0.utf8))) as? [String: Any]
            }
        }

        var ok: Bool { json["ok"] as? Bool ?? false }
        var envelopeExit: Int32? { (json["exit"] as? Int).flatMap(Int32.init(exactly:)) }
        var result: [String: Any] { json["result"] as? [String: Any] ?? [:] }
        var error: [String: Any]? { json["error"] as? [String: Any] }
        var code: String? { error?["code"] as? String }
        var stdoutText: String { String(bytes: stdout, encoding: .utf8) ?? "" }
    }

    var binary: URL
    var socketPath: String?
    var extraEnvironment: [String: String] = [:]
    var timeout: TimeInterval = 30

    static var binaryFromEnvironment: URL? {
        guard let path = ProcessInfo.processInfo.environment["TARTELET_CLI"], !path.isEmpty else {
            return nil
        }
        return URL(fileURLWithPath: path)
    }

    static func requireBinary() throws -> URL {
        guard let url = binaryFromEnvironment else {
            throw XCTSkip("Set TARTELET_CLI to the shipped tartelet binary; scripts/cli-harness.sh builds it")
        }
        guard FileManager.default.isExecutableFile(atPath: url.path) else {
            XCTFail("TARTELET_CLI is not an executable: \(url.path)")
            throw XCTSkip("TARTELET_CLI is not executable")
        }
        return url
    }

    /// Runs the binary as a subprocess. `socketPath` nil unsets `TARTELET_CONTROL_SOCKET`.
    /// The wait happens off the main actor: the control server answers on that actor, as the app does.
    /// `stdin` nil leaves the helper on `/dev/null`; a value is written to a pipe, as `auth set --stdin` needs.
    func run(
        _ arguments: [String], socketPath: String?? = nil, environment: [String: String] = [:], stdin: Data? = nil
    ) async throws -> Reply {
        let binary = binary
        let timeout = timeout
        var env = ProcessInfo.processInfo.environment
        env["TARTELET_CLI"] = binary.path
        let socket = socketPath ?? self.socketPath
        if let socket {
            env[ControlSocket.environmentKey] = socket
        } else {
            env.removeValue(forKey: ControlSocket.environmentKey)
        }
        extraEnvironment.forEach { env[$0.key] = $0.value }
        environment.forEach { env[$0.key] = $0.value }
        let environment = env

        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global().async {
                do {
                    continuation.resume(returning: try Self.launch(
                        binary: binary, arguments: arguments, environment: environment, timeout: timeout, stdin: stdin
                    ))
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private static func launch(
        binary: URL, arguments: [String], environment: [String: String], timeout: TimeInterval, stdin: Data?
    ) throws -> Reply {
        let process = Process()
        process.executableURL = binary
        process.arguments = arguments
        process.environment = environment

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        let stdinPipe = stdin == nil ? nil : Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe
        process.standardInput = stdinPipe ?? FileHandle.nullDevice

        try process.run()
        if let stdin, let stdinPipe {
            stdinPipe.fileHandleForWriting.write(stdin)
            try stdinPipe.fileHandleForWriting.close()
        }

        let stdoutBox = DataBox()
        let stderrBox = DataBox()
        let group = DispatchGroup()
        group.enter()
        DispatchQueue.global().async {
            stdoutBox.data = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }
        group.enter()
        DispatchQueue.global().async {
            stderrBox.data = stderrPipe.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }

        let deadline = Date().addingTimeInterval(timeout)
        while process.isRunning, Date() < deadline {
            Thread.sleep(forTimeInterval: 0.02)
        }
        if process.isRunning {
            process.terminate()
            let killDeadline = Date().addingTimeInterval(2)
            while process.isRunning, Date() < killDeadline {
                Thread.sleep(forTimeInterval: 0.02)
            }
            if process.isRunning {
                kill(process.processIdentifier, SIGKILL)
            }
            process.waitUntilExit()
            XCTFail("tartelet \(arguments.joined(separator: " ")) did not exit within \(timeout) s")
        } else {
            process.waitUntilExit()
        }
        group.wait()

        let stdout = stdoutBox.data
        let json = (try? JSONSerialization.jsonObject(with: stdout) as? [String: Any]) ?? [:]
        return Reply(
            arguments: arguments, exit: process.terminationStatus, stdout: stdout, stderrData: stderrBox.data, json: json
        )
    }
}

/// A `ControlServer` the harness talks to. Tests that need a custom handler build one of these.
final class CLIHarnessServer {
    let path: String
    private let server: ControlServer

    init(
        path: String = "\(testDirectory.path)/tt-cli-\(UUID().uuidString.prefix(8)).sock",
        requestTimeout: Duration = .seconds(5),
        answerLimit: Duration = .seconds(600),
        peerUID: @escaping @Sendable (Int32) -> uid_t? = ControlServer.peerUID,
        readOnlyAccess: @escaping @Sendable (uid_t) -> Bool = { _ in false },
        sharesSocket: @escaping @Sendable () -> Bool = { false },
        handle: @escaping ControlServer.Handler
    ) {
        self.path = path
        server = ControlServer(
            socketPath: path, logger: SilentLogger(), requestTimeout: requestTimeout, answerLimit: answerLimit,
            peerUID: peerUID, readOnlyAccess: readOnlyAccess, sharesSocket: sharesSocket, handle: handle
        )
    }

    func start() {
        XCTAssertEqual(server.start(), .listening, "control server listens at \(path)")
    }

    func stop() {
        server.stop()
        unlink(path)
    }
}

enum CLIEnvelope {
    /// One JSON object, keys `ok`, `exit`, `app`, and exactly one of `result` or `error`.
    static func assertValid(_ reply: CLIBinaryHarness.Reply, file: StaticString = #filePath, line: UInt = #line) {
        let text = reply.stdoutText
        XCTAssertFalse(text.isEmpty, "empty stdout for \(reply.arguments)", file: file, line: line)
        XCTAssertEqual(text.filter { $0 == "\n" }.count, 1, "exactly one JSON line: \(text)", file: file, line: line)
        XCTAssertTrue(text.hasSuffix("\n"), "reply ends with a newline", file: file, line: line)
        XCTAssertFalse(reply.json.isEmpty, "stdout is not a JSON object: \(text)", file: file, line: line)

        let keys = Set(reply.json.keys)
        XCTAssertTrue(keys.isSubset(of: ["ok", "exit", "app", "result", "error"]), "unexpected keys \(keys) in \(text)", file: file, line: line)
        XCTAssertNotNil(reply.json["ok"] as? Bool, "ok is a bool", file: file, line: line)
        XCTAssertNotNil(reply.json["exit"] as? Int, "exit is an int", file: file, line: line)
        XCTAssertTrue(reply.json.keys.contains("app"), "app is always present", file: file, line: line)

        let hasResult = reply.json["result"] != nil && !(reply.json["result"] is NSNull)
        let hasError = reply.json["error"] != nil && !(reply.json["error"] is NSNull)
        if reply.ok {
            XCTAssertTrue(hasResult, "ok true carries result: \(text)", file: file, line: line)
            XCTAssertFalse(hasError, "ok true never carries error: \(text)", file: file, line: line)
        } else {
            XCTAssertTrue(hasError, "ok false carries error: \(text)", file: file, line: line)
            XCTAssertFalse(hasResult, "ok false never carries result: \(text)", file: file, line: line)
            XCTAssertNotNil(reply.error?["code"] as? String, "error.code", file: file, line: line)
            XCTAssertNotNil(reply.error?["message"] as? String, "error.message", file: file, line: line)
        }
        XCTAssertEqual(reply.exit, reply.envelopeExit, "process exit equals envelope exit for \(reply.arguments): \(text)", file: file, line: line)
    }
}

private final class DataBox: @unchecked Sendable {
    var data = Data()
}
