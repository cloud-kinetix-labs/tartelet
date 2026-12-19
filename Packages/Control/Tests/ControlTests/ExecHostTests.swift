import ControlClient
import ControlData
import ControlProtocol
import Darwin
import Foundation
import LoggingDomain
import XCTest

/// `--host`: the same command on another Mac, with ssh replaced by a script that writes down what it was asked and
/// answers as it is told to, while a local app runs that must not be asked.
final class ExecHostTests: XCTestCase {
    private static let reply = [
        #"{"app":{"build":"9","pid":1,"version":"1.0"},"exit":0,"ok":true,"result":{"#,
        #""exitCode":7,"stderr":"","stdout":"far","stderrTruncated":false,"stdoutTruncated":false,"vm":"ci-mac"}}"#
    ].joined()
    private var folder: URL!
    private var path = ""
    private var servers: [ControlServer] = []
    private let asked = Mark()

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "ControlTests-host-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        path = "/tmp/tt-host-\(UUID().uuidString.prefix(8)).sock"
        let ssh = folder.appending(path: "ssh").path(percentEncoded: false)
        try Data(Self.ssh.utf8).write(to: URL(fileURLWithPath: ssh))
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: ssh)
        setenv("HOST_TEST_LOG", folder.appending(path: "ssh.log").path(percentEncoded: false), 1)
        setenv("HOST_TEST_REPLY", Self.reply, 1)
    }

    override func tearDown() {
        servers.forEach { $0.stop() }
        servers = []
        unlink(path)
        for name in ["HOST_TEST_LOG", "HOST_TEST_REPLY", "HOST_TEST_EXIT", "HOST_TEST_SAYS"] {
            unsetenv(name)
        }
        try? FileManager.default.removeItem(at: folder)
        super.tearDown()
    }

    /// `#!/bin/bash`: what it was asked, one argument a line, then what it read, then the answer it was told to give.
    private static let ssh = "#!/bin/bash\n" + #"""
    printf '%s\n' "$@" > "$HOST_TEST_LOG"
    cat > "$HOST_TEST_LOG.stdin"
    printf '%s' "$HOST_TEST_SAYS" >&2
    printf '%s\n' "$HOST_TEST_REPLY"
    exit "${HOST_TEST_EXIT:-7}"
    """#

    private func server() -> ControlServer {
        let asked = asked
        let server = ControlServer(socketPath: path, logger: SilentLogger()) { _ in
            asked.raise()
            return ControlJSON.line(ControlReply(app: nil, result: Empty()))
        }
        servers.append(server)
        return server
    }

    private func client(hosts: String) throws -> ControlClient {
        var client = ControlClient(socketPath: path, version: .init(version: "1.0", build: "7"), timeout: .seconds(10))
        client.sshExecutable = folder.appending(path: "ssh").path(percentEncoded: false)
        client.hostsFile = folder.appending(path: "hosts.json")
        try Data(hosts.utf8).write(to: client.hostsFile)
        return client
    }

    private func said() throws -> [String] {
        try String(contentsOf: folder.appending(path: "ssh.log"), encoding: .utf8).split(separator: "\n").map(String.init)
    }

    func testAHostRunsTheSameCommandThereAndItsReplyIsThisCommandsReply() throws {
        XCTAssertEqual(server().start(), .listening)
        var client = try client(hosts: """
            {"hosts": {"studio": {"ssh": "someone@studio.example"}, "lab": {"ssh": "lab.example", "tartelet": "/opt/bin/tartelet --quiet"}}}
            """)
        let input = Data("going\nover\n".utf8)
        client.standardInput = { input }
        let result = client.run(["vm", "exec", "ci-mac", "--host", "studio", "--timeout", "5", "--", "sh", "-c", "echo \"hi there\"; echo $HOME"])
        XCTAssertEqual(result.exit, 0, result.stdout + result.stderr)
        let reply = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(result.stdout.utf8)) as? [String: Any])
        XCTAssertEqual(reply["exit"] as? Int, 0)
        XCTAssertEqual((reply["result"] as? [String: Any])?["exitCode"] as? Int, 7)
        XCTAssertEqual((reply["app"] as? [String: Any])?["build"] as? String, "9", "the reply is the other Mac's app's")
        XCTAssertEqual(result.stderr, "")
        XCTAssertEqual(try said(), [
            "-T", "-o", "BatchMode=yes", "-o", "ConnectTimeout=15", "--", "someone@studio.example",
            "tartelet 'vm' 'exec' 'ci-mac' '--timeout' '5' '--' 'sh' '-c' 'echo \"hi there\"; echo $HOME'"
        ], "one command line for the other Mac's shell, each word quoted, without --host")
        XCTAssertEqual(try Data(contentsOf: folder.appending(path: "ssh.log.stdin")), input, "this command's input travels on")

        _ = client.run(["vm", "exec", "ci-mac", "--host", "lab", "--", "uptime"])
        XCTAssertEqual(try said().last, "/opt/bin/tartelet --quiet 'vm' 'exec' 'ci-mac' '--' 'uptime'")
        XCTAssertFalse(asked.isRaised, "the Mac on this desk is not asked about a VM on another")
    }

    func testATerminalSendsNoInputToTheHost() throws {
        var client = try client(hosts: #"{"hosts": {"studio": {"ssh": "someone@studio.example"}}}"#)
        client.standardInput = { nil }
        _ = client.run(["vm", "exec", "ci-mac", "--host", "studio", "--", "cat"])
        XCTAssertEqual(try Data(contentsOf: folder.appending(path: "ssh.log.stdin")), Data())
    }

    func testAnUnknownHostOrABrokenHostsFileIsAUsageErrorThatReachesNoMac() throws {
        var client = try client(hosts: #"{"hosts": {"studio": {"ssh": "someone@studio.example"}}}"#)
        client.sshExecutable = "/usr/bin/false"
        let unknown = client.run(["vm", "exec", "ci-mac", "--host", "desk", "--", "uptime"])
        XCTAssertEqual(unknown.exit, 2)
        XCTAssertEqual((try json(unknown.stdout)["error"] as? [String: Any])?["code"] as? String, "unknownHost")
        XCTAssertTrue(unknown.stderr.contains("No Mac is named desk in \(client.hostsFile.path)"))
        XCTAssertTrue(unknown.stderr.contains(#"{"hosts": {"desk": {"ssh": "user@example"}}}"#), "the message shows the file's shape")

        try Data("not json".utf8).write(to: client.hostsFile)
        let broken = client.run(["vm", "exec", "ci-mac", "--host", "studio", "--", "uptime"])
        XCTAssertEqual(broken.exit, 2)
        XCTAssertEqual((try json(broken.stdout)["error"] as? [String: Any])?["code"] as? String, "hostsFile")

        try FileManager.default.removeItem(at: client.hostsFile)
        let absent = client.run(["vm", "exec", "ci-mac", "--host", "studio", "--", "uptime"])
        XCTAssertEqual((try json(absent.stdout)["error"] as? [String: Any])?["code"] as? String, "unknownHost", "a file that is not there names no Mac")

        try Data(#"{"hosts": {"studio": {"tartelet": "x"}}}"#.utf8).write(to: client.hostsFile)
        let noDestination = client.run(["vm", "exec", "ci-mac", "--host", "studio", "--", "uptime"])
        XCTAssertEqual((try json(noDestination.stdout)["error"] as? [String: Any])?["code"] as? String, "hostsFile")
    }

    func testAMacThatCannotBeReachedEndsWithSshsOwnCodeAndWords() throws {
        var client = try client(hosts: #"{"hosts": {"studio": {"ssh": "someone@studio.example"}}}"#)
        setenv("HOST_TEST_EXIT", "255", 1)
        setenv("HOST_TEST_SAYS", "ssh: connect to host studio.example port 22: Operation timed out", 1)
        setenv("HOST_TEST_REPLY", "", 1)
        let timedOut = client.run(["vm", "exec", "ci-mac", "--host", "studio", "--", "uptime"])
        XCTAssertEqual(timedOut.exit, 255)
        XCTAssertEqual((try json(timedOut.stdout)["error"] as? [String: Any])?["code"] as? String, "unreachableHost")
        XCTAssertTrue(timedOut.stderr.contains("someone@studio.example could not be asked over ssh (exit 255): ssh: connect to host"), timedOut.stderr)

        setenv("HOST_TEST_EXIT", "127", 1)
        setenv("HOST_TEST_SAYS", "zsh: command not found: tartelet", 1)
        let noCommand = client.run(["vm", "exec", "ci-mac", "--host", "studio", "--", "uptime"])
        XCTAssertEqual((try json(noCommand.stdout)["error"] as? [String: Any])?["code"] as? String, "unreachableHost")
        XCTAssertTrue(noCommand.stderr.hasSuffix("zsh: command not found: tartelet\n"), noCommand.stderr)

        // A command on the other Mac may itself end with 255: its reply is still the answer.
        setenv("HOST_TEST_EXIT", "255", 1)
        setenv("HOST_TEST_SAYS", "", 1)
        setenv("HOST_TEST_REPLY", Self.reply, 1)
        let endedSo = client.run(["vm", "exec", "ci-mac", "--host", "studio", "--", "sh", "-c", "exit 255"])
        XCTAssertEqual(endedSo.exit, 0, "the reply's own exit, not ssh's")
        XCTAssertEqual((try json(endedSo.stdout)["ok"] as? Bool), true)

        client.sshExecutable = "/usr/bin/false"
        let silent = client.run(["vm", "exec", "ci-mac", "--host", "studio", "--", "uptime"])
        XCTAssertEqual((try json(silent.stdout)["error"] as? [String: Any])?["code"] as? String, "unreachableHost")
        XCTAssertEqual(silent.exit, 255)
    }

    func testHelpIsThisCommandsOnlyBeforeTheDashes() throws {
        let client = try client(hosts: "{}")
        let help = client.run(["vm", "exec", "--help"])
        XCTAssertEqual(help.exit, 0)
        let helpText = ((try json(help.stdout)["result"] as? [String: Any])?["text"] as? String) ?? ""
        XCTAssertTrue(helpText.hasPrefix("Usage: tartelet vm exec <NAME> [--timeout S] [--user USER] [--host NAME] -- <COMMAND>...\n"), help.stdout)
        XCTAssertTrue(helpText.contains("--timeout S  Seconds the command may run: 1 to 540, 120 when not given."))
        let own = client.run(["vm", "exec", "ci-mac", "--", "git", "--help"])
        XCTAssertEqual(own.exit, 69, "a --help after -- is the command's own: with no app it is not run")
        XCTAssertEqual((try json(own.stdout)["error"] as? [String: Any])?["code"] as? String, "not-running")
    }

    private func json(_ text: String) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
    }
}

private final class Mark: @unchecked Sendable {
    private let lock = NSLock()
    private var raised = false

    var isRaised: Bool {
        lock.withLock { raised }
    }

    func raise() {
        lock.withLock { raised = true }
    }
}
