import ControlClient
import Foundation

let argv = Array(CommandLine.arguments.dropFirst())
if argv == ["mcp", "serve"] {
    exit(MCPServer.serve())
}
let result = ControlClient().run(argv, terminal: isatty(STDOUT_FILENO) == 1)
FileHandle.standardOutput.write(Data(result.stdout.utf8))
FileHandle.standardError.write(Data(result.stderr.utf8))
exit(result.exit)
