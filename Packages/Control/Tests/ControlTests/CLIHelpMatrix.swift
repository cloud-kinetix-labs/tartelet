@testable import ControlClient
import ControlProtocol
import Foundation
import XCTest

extension CLIBinaryHarnessTests {
    func testHelpMatrixMatchesMainOffline() async throws {
        let socket = testDirectory.appending(path: "missing.sock").path
        let current = CLIBinaryHarness(binary: try CLIBinaryHarness.requireBinary(), socketPath: socket)
        let client = ControlClient(environment: [ControlSocket.environmentKey: socket], executableURL: current.binary)
        let main = ProcessInfo.processInfo.environment["TARTELET_MAIN_CLI"].map { path in
            CLIBinaryHarness(binary: URL(fileURLWithPath: path), socketPath: socket)
        }
        let cases = CLIHelpMatrix.cases()
        var changed: [String] = []
        for (arguments, expectation) in cases.sorted(by: { $0.key.lexicographicallyPrecedes($1.key) }) {
            let label = arguments.map { $0.contains(" ") ? "\"\($0)\"" : $0 }.joined(separator: " ")
            let reply: CLIBinaryHarness.Reply
            if main != nil || CLIHelpMatrix.signedCases.contains(arguments) {
                reply = try await current.run(arguments)
            } else {
                reply = try CLIHelpMatrix.run(arguments, in: client)
            }
            let baseline = try await main?.run(arguments)
            if let baseline {
                XCTAssertEqual(baseline.exit, expectation == .forwarded ? 69 : 0, "main: \(label)")
                if reply.exit != baseline.exit || reply.stdout != baseline.stdout || reply.stderrData != baseline.stderrData {
                    changed.append(label)
                }
            }
            if expectation == .usage {
                XCTAssertEqual(reply.exit, 2, label)
                XCTAssertEqual(reply.code, "usage", label)
                XCTAssertNil(reply.json["result"], label)
                continue
            }
            XCTAssertEqual(reply.exit, expectation == .forwarded ? 69 : 0, label)
            if let baseline {
                XCTAssertEqual(reply.stderrData, baseline.stderrData, label)
                XCTAssertEqual(reply.stdout, baseline.stdout, label)
            } else if expectation == .forwarded {
                XCTAssertEqual(reply.code, "not-running", label)
            } else if arguments == ["--version"] {
                let version = try await current.run(["version"])
                XCTAssertEqual(reply.stdout, version.stdout, label)
                XCTAssertEqual(reply.stderrData, version.stderrData, label)
            } else {
                XCTAssertTrue(reply.stderrData.isEmpty, label)
                XCTAssertEqual(reply.stdout, CLIHelpMatrix.mainHelp(arguments), label)
                XCTAssertEqual((reply.result["commands"] as? [Any])?.count, ControlCommands.all.count, label)
            }
        }
        print("Help matrix: \(cases.count) cases")
        if main != nil {
            print("Changed from main (\(changed.count)): \(changed.joined(separator: ", "))")
        }
    }
}

private enum CLIHelpMatrix {
    enum Expectation {
        case unchanged
        case usage
        case forwarded
    }

    private static let flags = ControlClient.TopLevelFlag.allCases.map(\.rawValue)
    private static let helpFlags = flags.filter(ControlClient.TopLevelFlag.isHelp)

    // Launch each command and top-level flag in the signed app, then exercise
    // permutations in process. A comparison with main launches both binaries for every case.
    static let signedCases = Set(
        ControlCommands.all.map { $0.words + ["--help"] }
            + flags.flatMap { flag in [[flag], ["help", flag]] + helpFlags.map { [flag, $0] } }
    )

    static func run(_ arguments: [String], in client: ControlClient) throws -> CLIBinaryHarness.Reply {
        let result = client.run(arguments)
        let stdout = Data(result.stdout.utf8)
        let json = try JSONSerialization.jsonObject(with: stdout) as? [String: Any] ?? [:]
        return CLIBinaryHarness.Reply(
            arguments: arguments, exit: result.exit, stdout: stdout, stderrData: Data(result.stderr.utf8), json: json
        )
    }

    static func cases() -> [[String]: Expectation] {
        var cases: [[String]: Expectation] = [[]: .unchanged]
        func add(_ topic: [String], _ expected: Expectation) {
            cases[["help"] + topic] = expected
            for flag in helpFlags {
                cases[[flag] + topic] = expected
                cases[topic + [flag]] = expected
                cases[["help"] + topic + [flag]] = expected
            }
        }

        add([], .unchanged)
        add(["--"], .unchanged)
        for flag in helpFlags {
            cases[["--", flag]] = .forwarded
            cases[["--version", "--", flag]] = .forwarded
        }
        for flag in flags {
            cases[[flag]] = .unchanged
            add([flag], .unchanged)
            for second in flags {
                add([flag, second], .unchanged)
            }
        }
        var groups = Set<[String]>()
        for command in ControlCommands.all {
            for length in 1...command.words.count {
                let words = Array(command.words.prefix(length))
                add(words, .unchanged)
                add([words.joined(separator: " ")], .unchanged)
                if length < command.words.count {
                    groups.insert(words)
                }
            }
        }

        cases[["help", "status", "bogus"]] = .usage
        add(["bogus"], .usage)
        add(["--bogus"], .usage)
        add(["--version", "bogus"], .usage)
        add(["bogus", "--version"], .usage)
        for group in groups {
            add(group + ["bogus"], .usage)
            cases[["help", (group + ["bogus"]).joined(separator: " ")]] = .usage
        }
        return cases
    }

    // A shallow checkout can run the same cases without a second app. Keep main's
    // argument routing here, including its treatment of quoted names as one token.
    static func mainHelp(_ arguments: [String]) -> Data {
        let topic: [String]
        if let first = arguments.first, first == "help" || helpFlags.contains(first) {
            topic = Array(arguments.dropFirst())
        } else {
            topic = arguments.filter { !helpFlags.contains($0) }
        }
        return ControlJSON.line(ControlReply(app: nil, result: ControlHelp(argv: topic)))
    }
}
