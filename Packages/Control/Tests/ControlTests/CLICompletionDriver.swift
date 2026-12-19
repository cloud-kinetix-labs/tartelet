import ControlProtocol
import Foundation
import XCTest

/// Runs a generated completion script in bash, zsh or fish and returns the words it would offer.
enum CLICompletionDriver {
    struct Output {
        var status: Int32
        var stdout: String
        var stderr: String
    }

    static func bashOffers(
        harness: CLIBinaryHarness, words: [String], socketPath: String? = nil
    ) async throws -> [String] {
        let scriptURL = try await writeScript(harness, shell: "bash", socketPath: socketPath)
        defer { try? FileManager.default.removeItem(at: scriptURL) }
        let completed = resolved(words, binary: harness.binary.path)
        let driver = """
        source \(quote(scriptURL.path))
        spec=$(complete -p tartelet 2>/dev/null || complete -p \(quote(harness.binary.path)) 2>/dev/null || true)
        func=""
        set -- $spec
        while [ $# -gt 0 ]; do
          if [ "$1" = "-F" ]; then
            shift
            func="$1"
            break
          fi
          shift
        done
        if [ -z "$func" ]; then
          echo "no bash completion function registered for tartelet" >&2
          exit 1
        fi
        COMP_WORDS=(\(completed.map(quote).joined(separator: " ")))
        COMP_CWORD=$(( ${#COMP_WORDS[@]} - 1 ))
        COMP_LINE="${COMP_WORDS[*]}"
        COMP_POINT=${#COMP_LINE}
        COMPREPLY=()
        "$func"
        printf '%s\\n' "${COMPREPLY[@]}"
        """
        return try await offers(
            executable: "/bin/bash", arguments: ["--noprofile", "--norc", "-c", driver],
            harness: harness, socketPath: socketPath, label: "bash"
        )
    }

    static func zshOffers(
        harness: CLIBinaryHarness, words: [String], socketPath: String? = nil
    ) async throws -> [String] {
        let scriptURL = try await writeScript(harness, shell: "zsh", socketPath: socketPath)
        defer { try? FileManager.default.removeItem(at: scriptURL) }
        let completed = resolved(words, binary: harness.binary.path)
        let driver = """
        source \(quote(scriptURL.path))
        words=(\(completed.map(quote).joined(separator: " ")))
        CURRENT=${#words}
        compadd() {
          if [ "$1" = "-a" ]; then
            eval "print -l -- \\${$2[@]}"
          else
            print -l -- "$@"
          fi
        }
        _tartelet
        """
        return try await offers(
            executable: "/bin/zsh", arguments: ["-f", "-c", driver],
            harness: harness, socketPath: socketPath, label: "zsh"
        )
    }

    static func fishOffers(
        harness: CLIBinaryHarness, line: String, socketPath: String? = nil
    ) async throws -> [String] {
        let fish = try requireFish()
        let scriptURL = try await writeScript(harness, shell: "fish", socketPath: socketPath)
        defer { try? FileManager.default.removeItem(at: scriptURL) }
        let driver = """
        source \(quote(scriptURL.path))
        complete -C \(quote(line))
        """
        let offered = try await offers(
            executable: fish, arguments: ["--no-config", "-c", driver],
            harness: harness, socketPath: socketPath, label: "fish"
        )
        return offered.map { $0.split(separator: "\t", maxSplits: 1).first.map(String.init) ?? $0 }
    }

    private static func requireFish() throws -> String {
        let candidates = [
            "/opt/homebrew/bin/fish",
            "/usr/local/bin/fish",
            "/usr/bin/fish"
        ]
        if let found = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) {
            return found
        }
        XCTFail("fish is required to drive the generated fish completion script")
        throw NSError(domain: "CLICompletionDriver", code: 1, userInfo: [
            NSLocalizedDescriptionKey: "fish is required to drive the generated fish completion script"
        ])
    }

    private static func writeScript(
        _ harness: CLIBinaryHarness, shell: String, socketPath: String?
    ) async throws -> URL {
        let reply = try await harness.run(
            ["completion", shell], socketPath: socketPath.map { Optional($0) } ?? .some(nil)
        )
        XCTAssertEqual(reply.exit, 0, reply.stderr)
        let url = FileManager.default.temporaryDirectory
            .appending(path: "tartelet-completion-\(UUID().uuidString).\(shell)")
        try reply.stdout.write(to: url)
        return url
    }

    private static func resolved(_ words: [String], binary: String) -> [String] {
        var completed = words
        if completed.first == "tartelet" {
            completed[0] = binary
        }
        return completed
    }

    private static func offers(
        executable: String, arguments: [String], harness: CLIBinaryHarness, socketPath: String?, label: String
    ) async throws -> [String] {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.environment = environment(harness, socketPath: socketPath)
        let stdout = Pipe()
        let stderr = Pipe()
        process.standardOutput = stdout
        process.standardError = stderr
        process.standardInput = FileHandle.nullDevice
        let finished = try await launch(process, stdout: stdout, stderr: stderr)
        XCTAssertEqual(finished.status, 0, "\(label) completion driver failed: \(finished.stderr)\n\(finished.stdout)")
        return finished.stdout.split(whereSeparator: \.isNewline).map(String.init).filter { !$0.isEmpty }
    }

    private static func environment(_ harness: CLIBinaryHarness, socketPath: String?) -> [String: String] {
        var environment = ProcessInfo.processInfo.environment
        environment["TARTELET_CLI"] = harness.binary.path
        let helpers = harness.binary.deletingLastPathComponent().path
        environment["PATH"] = helpers + ":" + (environment["PATH"] ?? "/usr/bin:/bin")
        if let socketPath {
            environment[ControlSocket.environmentKey] = socketPath
        } else if let socket = harness.socketPath {
            environment[ControlSocket.environmentKey] = socket
        } else {
            environment.removeValue(forKey: ControlSocket.environmentKey)
        }
        return environment
    }

    /// The wait happens off the main actor: name completion asks the control server, which answers there.
    private static func launch(_ process: Process, stdout: Pipe, stderr: Pipe) async throws -> Output {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global().async {
                do {
                    try process.run()
                    let outBox = PipeBox()
                    let errBox = PipeBox()
                    let group = DispatchGroup()
                    group.enter()
                    DispatchQueue.global().async {
                        outBox.text = String(bytes: stdout.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
                        group.leave()
                    }
                    group.enter()
                    DispatchQueue.global().async {
                        errBox.text = String(bytes: stderr.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
                        group.leave()
                    }
                    process.waitUntilExit()
                    group.wait()
                    continuation.resume(
                        returning: Output(status: process.terminationStatus, stdout: outBox.text, stderr: errBox.text)
                    )
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private static func quote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}

private final class PipeBox: @unchecked Sendable {
    var text = ""
}
