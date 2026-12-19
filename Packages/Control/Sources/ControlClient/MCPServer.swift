import ControlProtocol
import Darwin
import Foundation

/// `tartelet mcp serve`: JSON-RPC on stdin and stdout, one tool per control command.
public enum MCPServer {
    public static func serve(client: ControlClient = ControlClient()) -> Int32 {
        var client = client
        // stdin is the MCP transport, so a guest command started through a tool gets no process stdin.
        client.standardInput = { nil }
        var leftover = Data()
        while true {
            let chunk = FileHandle.standardInput.availableData
            if chunk.isEmpty {
                return 0
            }
            leftover.append(chunk)
            while let line = popLine(&leftover) {
                if line.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    continue
                }
                if let reply = handle(line, client: client) {
                    write(reply)
                }
            }
        }
    }

    static func handle(_ line: String, client: ControlClient) -> [String: Any]? {
        guard let data = line.data(using: .utf8),
              let message = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return error(id: nil, code: -32_700, message: "Parse error")
        }
        let method = message["method"] as? String
        let id = message["id"]
        if method == nil {
            return nil
        }
        if id == nil {
            return nil
        }
        switch method {
        case "initialize":
            return result(id: id, initialize(message["params"] as? [String: Any], client: client))
        case "ping":
            return result(id: id, [:])
        case "tools/list":
            return result(id: id, ["tools": ControlMCP.tools()])
        case "tools/call":
            return call(id: id, params: message["params"] as? [String: Any] ?? [:], client: client)
        default:
            return error(id: id, code: -32_601, message: "Method not found: \(method ?? "")")
        }
    }

    private static func initialize(_ params: [String: Any]?, client: ControlClient) -> [String: Any] {
        let requested = params?["protocolVersion"] as? String
        let version = requested.flatMap { ControlMCP.protocolVersions.contains($0) ? $0 : nil }
            ?? ControlMCP.defaultProtocolVersion
        return [
            "protocolVersion": version,
            "capabilities": ["tools": [:] as [String: Any]],
            "serverInfo": [
                "name": "tartelet",
                "version": client.version.version
            ],
            "instructions": "Each tool is one tartelet control command. Results are the CLI JSON envelope."
        ]
    }

    private static func call(id: Any?, params: [String: Any], client: ControlClient) -> [String: Any] {
        guard let name = params["name"] as? String, let command = ControlMCP.command(named: name) else {
            return error(id: id, code: -32_602, message: "Unknown tool: \(params["name"] as? String ?? "")")
        }
        let arguments = params["arguments"] as? [String: Any] ?? [:]
        let argv = ControlMCP.argv(for: command, arguments: arguments)
        var client = client
        if command.words == ["analytics", "report"], let report = arguments["report"] as? String {
            let payload = Data(report.utf8)
            client.standardInput = { payload }
        }
        let reply = client.run(argv)
        if !reply.stderr.isEmpty {
            FileHandle.standardError.write(Data(reply.stderr.utf8))
        }
        let envelope = (try? JSONSerialization.jsonObject(with: Data(reply.stdout.utf8)) as? [String: Any]) ?? [
            "ok": false,
            "exit": Int(ControlExit.internalError.rawValue),
            "app": NSNull(),
            "error": ["code": "internal", "message": "The command's reply could not be read"]
        ]
        let ok = envelope["ok"] as? Bool ?? false
        let text = reply.stdout.trimmingCharacters(in: .newlines)
        return result(id: id, [
            "content": [["type": "text", "text": text]],
            "structuredContent": envelope,
            "isError": !ok
        ])
    }

    private static func result(id: Any?, _ value: [String: Any]) -> [String: Any] {
        ["jsonrpc": "2.0", "id": id ?? NSNull(), "result": value]
    }

    private static func error(id: Any?, code: Int, message: String) -> [String: Any] {
        [
            "jsonrpc": "2.0",
            "id": id ?? NSNull(),
            "error": ["code": code, "message": message]
        ]
    }

    private static func write(_ message: [String: Any]) {
        guard var data = try? JSONSerialization.data(withJSONObject: message) else {
            return
        }
        data.append(0x0A)
        FileHandle.standardOutput.write(data)
        fflush(stdout)
    }

    private static func popLine(_ buffer: inout Data) -> String? {
        guard let index = buffer.firstIndex(of: 0x0A) else {
            return nil
        }
        let line = buffer.subdata(in: buffer.startIndex ..< index)
        buffer.removeSubrange(buffer.startIndex ... index)
        return String(bytes: line, encoding: .utf8)
    }
}
