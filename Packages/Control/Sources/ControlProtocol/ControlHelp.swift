import Foundation

/// `tartelet help`: the same text a person used to read, now inside the JSON envelope.
public struct ControlHelp: Encodable, Equatable, Sendable {
    public var text: String
    public var command: String?
    public var commands: [Command]
    public var exits: [ControlExitDescription]

    public struct Command: Encodable, Equatable, Sendable {
        public var name: String
        public var summary: String
    }

    public init(argv: [String] = []) {
        text = ControlCommands.helpText(for: argv)
        if let (matched, _) = ControlCommands.match(argv), matched.name != "help" {
            command = matched.name
        }
        commands = ControlCommands.all.map { Command(name: $0.name, summary: $0.summary) }
        exits = ControlExit.allCases.map { ControlExitDescription(code: $0.rawValue, meaning: $0.meaning) }
    }
}
