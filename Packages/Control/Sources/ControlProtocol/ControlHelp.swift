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
        let matched = ControlCommands.match(argv)?.command
        command = matched?.name
        let listed = matched.map { [$0] } ?? ControlCommands.all
        commands = listed.map { Command(name: $0.name, summary: $0.summary) }
        exits = ControlExit.allCases.map { ControlExitDescription(code: $0.rawValue, meaning: $0.meaning) }
    }
}
