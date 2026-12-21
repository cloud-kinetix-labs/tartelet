@testable import ControlClient
import ControlProtocol
import Foundation

enum CLIHelpMatrix {
    enum Expectation {
        case unchanged
        case usage
        case forwarded
    }

    private static let flags = ControlClient.TopLevelFlag.allCases.map(\.rawValue)
    private static let helpFlags = flags.filter(ControlClient.TopLevelFlag.isHelp)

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
