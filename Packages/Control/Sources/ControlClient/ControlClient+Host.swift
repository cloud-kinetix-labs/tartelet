import ControlProtocol
import Darwin
import Foundation

/// `--host`: the command on another Mac, over ssh.
extension ControlClient {
    /// Where `auth set` reads the secret: standard input, or a named environment variable of this process.
    /// The secret is never taken from argv, and never logged.
    func authSecret(_ invocation: ControlInvocation) -> AuthSecretSource? {
        let stdin = invocation.switches.contains("--stdin")
        let env = invocation.strings["--env"]?.first
        if stdin, env != nil {
            return .failure(failure(
                .usage, code: "usage",
                message: "auth set needs exactly one of --stdin or --env NAME. Usage: tartelet \(invocation.command.usage)"
            ))
        }
        if stdin {
            return .input { try self.standardInput() ?? Data() }
        }
        if let env {
            let value = ProcessInfo.processInfo.environment[env] ?? ""
            return .input { Data(value.utf8) }
        }
        return nil
    }

    /// The Mac `--host` names, when the command carries that flag. `analytics diagnose` uses `--host` to filter the
    /// fleet store on this Mac, so it is never sent over ssh.
    static func host(in argv: [String]) -> String? {
        guard let invocation = try? ControlCommands.parse(argv), invocation.command.words != ControlCommands.diagnose.words else {
            return nil
        }
        return invocation.strings["--host"]?.first
    }

    /// `--host`: the same command on another Mac. ssh runs its `tartelet`, which asks that Mac's app, and its reply is
    /// this command's reply. This command's standard input goes on to it; ssh is never asked for a password or a
    /// passphrase, which nobody could answer here, and it gets no terminal, so the reply stays one clean line.
    func remote(_ argv: [String], host: String) -> ControlClientResult {
        let hosts: ControlHosts
        do {
            hosts = try ControlHosts(contentsOf: hostsFile)
        } catch {
            return failure(.usage, code: "hostsFile", message: "The hosts file at \(hostsFile.path) could not be read: \(error.localizedDescription)")
        }
        guard let mac = hosts.hosts[host] else {
            let example = #"{"hosts": {"\#(host)": {"ssh": "user@example"}}}"#
            return failure(
                .usage, code: "unknownHost",
                message: "No Mac is named \(host) in \(hostsFile.path). The file names each Mac under \"hosts\", as \(example)"
            )
        }
        var forwarded = argv
        if let index = forwarded.firstIndex(of: "--host") {
            forwarded.removeSubrange(index ... min(index + 1, forwarded.count - 1))
        }
        var input: Data?
        do {
            if let invocation = try? ControlCommands.parse(forwarded), invocation.command.words == ["auth", "set"],
               let resolved = authSecret(invocation) {
                switch resolved {
                case let .failure(result):
                    return result
                case let .input(read):
                    input = try read()
                    if invocation.strings["--env"]?.first != nil {
                        forwarded = forwarded.filter { $0 != "--env" && $0 != invocation.strings["--env"]?.first }
                        if !forwarded.contains("--stdin") {
                            forwarded.append("--stdin")
                        }
                    }
                }
            } else {
                input = try standardInput()
            }
        } catch {
            return failure(.internalError, code: "internal", message: "The command's standard input could not be read: \(error.localizedDescription)")
        }
        let command = ([mac.tartelet] + forwarded.map(Self.shellWord)).joined(separator: " ")
        let outcome = Self.run(
            sshExecutable,
            ["-T", "-o", "BatchMode=yes", "-o", "ConnectTimeout=15", "--", mac.ssh, command],
            input: input
        )
        let said = String(decoding: outcome.stderr, as: UTF8.self).split(whereSeparator: \.isNewline).last.map(String.init) ?? ""
        let lastLine = String(decoding: outcome.stdout, as: UTF8.self).split(separator: "\n").last
        // A reply line is the other Mac's answer whatever ssh then exited with: a command there may itself end with 255.
        guard let line = lastLine,
              let reply = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any], reply["exit"] is NSNumber else {
            return failure(
                .unreachableHost, code: "unreachableHost",
                message: "\(mac.ssh) could not be asked over ssh (exit \(outcome.exit))"
                    + (said.isEmpty ? "" : ": \(said)")
            )
        }
        return output(Data((line + "\n").utf8))
    }

    /// Standard input read to its end when it is a pipe or a file. Anything else is left alone and nothing is sent: a
    /// terminal would wait for Ctrl-D, and the socket an agent's shell hands down may never end.
    public static func pipedStandardInput() throws -> Data? {
        guard carriesInput(STDIN_FILENO) else {
            return nil
        }
        let input = FileHandle.standardInput
        var data = Data()
        while data.count <= ControlRequest.maximumStandardInputBytes, let chunk = try input.read(upToCount: 1 << 16), !chunk.isEmpty {
            data += chunk
        }
        return data
    }

    /// Whether a descriptor carries standard input to pass on: a pipe or a file, which have an end.
    public static func carriesInput(_ fd: Int32) -> Bool {
        var status = stat()
        guard fstat(fd, &status) == 0 else {
            return false
        }
        let kind = status.st_mode & S_IFMT
        return kind == S_IFIFO || kind == S_IFREG
    }

    /// A word for the shell on the other Mac, which reads what ssh sends as one line.
    static func shellWord(_ word: String) -> String {
        "'" + word.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    struct ProcessOutcome {
        var exit: Int32
        var stdout: Data
        var stderr: Data
    }

    /// Runs a process to its end with `input` on its standard input, or nothing, and both of its outputs kept whole.
    static func run(_ executable: String, _ arguments: [String], input: Data?) -> ProcessOutcome {
        let process = Process()
        let output = Pipe()
        let errors = Pipe()
        let feeder = Pipe()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardInput = feeder
        process.standardOutput = output
        process.standardError = errors
        let ended = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in ended.signal() }
        let threads = DispatchQueue.global(qos: .utility)
        let kept = Kept()
        let drained = DispatchSemaphore(value: 0)
        do {
            try process.run()
        } catch {
            return ProcessOutcome(exit: 127, stdout: Data(), stderr: Data("\(executable) could not be run: \(error.localizedDescription)\n".utf8))
        }
        try? feeder.fileHandleForReading.close()
        // A process that leaves without reading its input breaks the pipe, which must end that write and not this command.
        _ = fcntl(feeder.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        threads.async {
            kept.errors = errors.fileHandleForReading.readDataToEndOfFile()
            drained.signal()
        }
        threads.async {
            if let input {
                UnixSocket.writeAll(feeder.fileHandleForWriting.fileDescriptor, input)
            }
            try? feeder.fileHandleForWriting.close()
        }
        let out = output.fileHandleForReading.readDataToEndOfFile()
        ended.wait()
        drained.wait()
        return ProcessOutcome(exit: process.terminationStatus, stdout: out, stderr: kept.errors)
    }
}

private final class Kept: @unchecked Sendable {
    var errors = Data()
}
