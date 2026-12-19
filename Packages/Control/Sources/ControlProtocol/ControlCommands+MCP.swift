import Foundation

/// `tartelet mcp serve`: an MCP server whose tools are the control commands.
public extension ControlCommands {
    internal static let mcp: [ControlCommand] = [
        ControlCommand(
            ["mcp", "serve"],
            summary: "Serve the control commands as MCP tools on stdin and stdout.",
            details: "Starts a Model Context Protocol server on standard input and output. Each tool is one control command "
                + "from this table, with the same flags, JSON envelope and exit code as the CLI. Local commands (`schema`, "
                + "`version`, `help`) work while the app is closed; every other tool talks to the control socket. "
                + "A streaming command stays CLI-only and is not a tool. Secret values never appear in tool results or errors. "
                + "The server writes only JSON-RPC on stdout.",
            answeredLocally: true, cliOnly: true,
            result: "MCP on stdio; no CLI envelope. Streaming commands stay CLI-only and are not tools."
        )
    ]
}
