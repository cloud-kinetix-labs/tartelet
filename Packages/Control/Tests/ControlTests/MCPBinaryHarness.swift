import ControlProtocol
import Darwin
import Foundation
import XCTest

/// Drives `tartelet mcp serve` as a subprocess over stdio JSON-RPC, against the same control socket the CLI harness uses.
final class MCPBinaryHarness: @unchecked Sendable {
    struct ToolCall {
        var name: String
        var arguments: [String: Any]
        var isError: Bool
        var text: String
        var envelope: [String: Any]
        var raw: [String: Any]

        var ok: Bool { envelope["ok"] as? Bool ?? false }
        var exit: Int32? { (envelope["exit"] as? Int).flatMap(Int32.init(exactly:)) }
        var result: [String: Any] { envelope["result"] as? [String: Any] ?? [:] }
        var error: [String: Any]? { envelope["error"] as? [String: Any] }
        var code: String? { error?["code"] as? String }
        var envelopeText: String {
            (try? JSONSerialization.data(withJSONObject: envelope)).flatMap { String(bytes: $0, encoding: .utf8) } ?? text
        }
    }

    let binary: URL
    var socketPath: String?
    var extraEnvironment: [String: String] = [:]
    var timeout: TimeInterval = 30

    private var process: Process?
    private var stdinPipe: Pipe?
    private var stdoutPipe: Pipe?
    private var stderrPipe: Pipe?
    private var stdin: FileHandle?
    private var stdout: FileHandle?
    private var stderr: FileHandle?
    private var nextID = 1
    private var leftover = Data()
    private let lock = NSLock()

    init(binary: URL, socketPath: String?) {
        self.binary = binary
        self.socketPath = socketPath
    }

    deinit {
        stop()
    }

    func start() throws {
        stop()
        leftover = Data()
        nextID = 1

        let process = Process()
        process.executableURL = binary
        process.arguments = ["mcp", "serve"]
        var env = ProcessInfo.processInfo.environment
        env["TARTELET_CLI"] = binary.path
        if let socketPath {
            env[ControlSocket.environmentKey] = socketPath
        } else {
            env.removeValue(forKey: ControlSocket.environmentKey)
        }
        for (key, value) in extraEnvironment {
            env[key] = value
        }
        process.environment = env

        let stdinPipe = Pipe()
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardInput = stdinPipe
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe
        try process.run()
        // The child owns the opposite ends. Leaving them open in this process keeps
        // `mcp serve` from seeing stdin EOF and can stall `stop()`.
        try stdinPipe.fileHandleForReading.close()
        try stdoutPipe.fileHandleForWriting.close()
        try stderrPipe.fileHandleForWriting.close()

        self.process = process
        self.stdinPipe = stdinPipe
        self.stdoutPipe = stdoutPipe
        self.stderrPipe = stderrPipe
        stdin = stdinPipe.fileHandleForWriting
        stdout = stdoutPipe.fileHandleForReading
        stderr = stderrPipe.fileHandleForReading

        _ = try request(
            "initialize",
            params: [
                "protocolVersion": "2024-11-05",
                "capabilities": [:] as [String: Any],
                "clientInfo": ["name": "tartelet-cli-harness", "version": "1"]
            ]
        )
        try notify("notifications/initialized")
    }

    func stop() {
        stdin?.closeFile()
        stdin = nil
        if let process {
            let pid = process.processIdentifier
            waitUntilStopped(process, timeout: 2)
            if process.isRunning {
                process.terminate()
                waitUntilStopped(process, timeout: 1)
            }
            if process.isRunning {
                kill(pid, SIGKILL)
                waitUntilStopped(process, timeout: 1)
            }
        }
        process = nil
        stdout?.closeFile()
        stderr?.closeFile()
        stdout = nil
        stderr = nil
        stdinPipe = nil
        stdoutPipe = nil
        stderrPipe = nil
    }

    /// Poll `isRunning`. `waitUntilExit` can block on the main actor after the child has exited.
    private func waitUntilStopped(_ process: Process, timeout: TimeInterval) {
        let deadline = Date().addingTimeInterval(timeout)
        while process.isRunning, Date() < deadline {
            Thread.sleep(forTimeInterval: 0.02)
        }
    }

    func listTools() throws -> [[String: Any]] {
        let result = try request("tools/list")
        return result["tools"] as? [[String: Any]] ?? []
    }

    func call(_ name: String, arguments: [String: Any] = [:]) throws -> ToolCall {
        let result = try request("tools/call", params: ["name": name, "arguments": arguments])
        let content = result["content"] as? [[String: Any]] ?? []
        let text = content.compactMap { $0["text"] as? String }.joined()
        let structured = result["structuredContent"] as? [String: Any]
        let parsed = structured
            ?? (try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
            ?? [:]
        return ToolCall(
            name: name,
            arguments: arguments,
            isError: result["isError"] as? Bool ?? false,
            text: text,
            envelope: parsed,
            raw: result
        )
    }

    func request(_ method: String, params: [String: Any]? = nil) throws -> [String: Any] {
        let id = nextID
        nextID += 1
        var message: [String: Any] = ["jsonrpc": "2.0", "id": id, "method": method]
        if let params {
            message["params"] = params
        }
        try write(message)
        let reply = try readMessage()
        if let error = reply["error"] as? [String: Any] {
            throw MCPHarnessError.rpc(error["message"] as? String ?? "\(error)")
        }
        guard let result = reply["result"] as? [String: Any] else {
            throw MCPHarnessError.protocolError("no result for \(method): \(reply)")
        }
        XCTAssertEqual(reply["id"] as? Int, id, "JSON-RPC id matches")
        return result
    }

    func notify(_ method: String, params: [String: Any]? = nil) throws {
        var message: [String: Any] = ["jsonrpc": "2.0", "method": method]
        if let params {
            message["params"] = params
        }
        try write(message)
    }

    private func write(_ message: [String: Any]) throws {
        guard let stdin else {
            throw MCPHarnessError.protocolError("MCP server is not running")
        }
        var data = try JSONSerialization.data(withJSONObject: message)
        data.append(0x0A)
        try stdin.write(contentsOf: data)
    }

    private func readMessage() throws -> [String: Any] {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let line = popLine() {
                guard let object = try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else {
                    throw MCPHarnessError.protocolError("stdout is not a JSON-RPC object: \(line)")
                }
                if object["method"] != nil, object["id"] == nil {
                    continue
                }
                return object
            }
            try fill(until: deadline)
        }
        throw MCPHarnessError.timedOut
    }

    private func popLine() -> String? {
        lock.lock()
        defer { lock.unlock() }
        guard let index = leftover.firstIndex(of: 0x0A) else {
            return nil
        }
        let line = leftover.subdata(in: leftover.startIndex ..< index)
        leftover.removeSubrange(leftover.startIndex ... index)
        return String(bytes: line, encoding: .utf8)
    }

    private func fill(until deadline: Date) throws {
        guard let stdout else {
            throw MCPHarnessError.protocolError("MCP server stdout is closed")
        }
        let remaining = deadline.timeIntervalSinceNow
        guard remaining > 0 else {
            throw MCPHarnessError.timedOut
        }
        var fds = [pollfd(fd: stdout.fileDescriptor, events: Int16(POLLIN), revents: 0)]
        let ready = poll(&fds, 1, Int32(remaining * 1_000))
        if ready == 0 {
            throw MCPHarnessError.timedOut
        }
        if ready < 0 {
            throw MCPHarnessError.protocolError("poll failed: \(String(cString: strerror(errno)))")
        }
        let chunk = stdout.availableData
        if chunk.isEmpty {
            let err = stderr.flatMap { String(bytes: $0.availableData, encoding: .utf8) } ?? ""
            throw MCPHarnessError.protocolError("MCP server closed stdout\(err.isEmpty ? "" : ": \(err)")")
        }
        lock.lock()
        leftover.append(chunk)
        lock.unlock()
    }
}

enum MCPHarnessError: Error, CustomStringConvertible {
    case rpc(String)
    case protocolError(String)
    case timedOut

    var description: String {
        switch self {
        case let .rpc(message):
            "MCP error: \(message)"
        case let .protocolError(message):
            message
        case .timedOut:
            "MCP server did not answer in time"
        }
    }
}

enum MCPTools {
    /// Tool names are the command words joined by `_`, derived from `tartelet schema`.
    static func name(for command: String) -> String {
        command.replacingOccurrences(of: " ", with: "_")
    }
}
