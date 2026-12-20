import Foundation

/// MCP tools generated from `ControlCommands.all`, the same table `tartelet schema` lists.
public enum ControlMCP {
    public static let protocolVersions = ["2025-06-18", "2025-03-26", "2024-11-05"]
    public static let defaultProtocolVersion = "2024-11-05"

    /// What a connecting agent reads first: how the tools answer, and the VM layout convention to follow before acting.
    public static let instructions = "Each tool is one tartelet control command. Results are the CLI JSON envelope.\n" + VMLayout.mcpInstructions

    /// Commands exposed as tools: everything that is not CLI-only and not streaming.
    public static var commands: [ControlCommand] {
        ControlCommands.all.filter { !$0.cliOnly && !$0.streaming }
    }

    public static func toolName(for command: ControlCommand) -> String {
        command.words.joined(separator: "_")
    }

    public static func command(named tool: String) -> ControlCommand? {
        commands.first { toolName(for: $0) == tool }
    }

    public static func tools() -> [[String: Any]] {
        commands.map(tool(for:))
    }

    public static func tool(for command: ControlCommand) -> [String: Any] {
        var description = command.summary
        if let details = command.details, !details.isEmpty {
            description += " " + details
        }
        description += " CLI: tartelet \(command.usage)."
        return [
            "name": toolName(for: command),
            "description": description,
            "inputSchema": inputSchema(for: command),
            "annotations": annotations(for: command)
        ]
    }

    public static func annotations(for command: ControlCommand) -> [String: Any] {
        [
            "title": command.name,
            "readOnlyHint": !command.writes,
            "destructiveHint": command.writes && command.destructive,
            "openWorldHint": false
        ]
    }

    public static func inputSchema(for command: ControlCommand) -> [String: Any] {
        var properties: [String: Any] = [:]
        var required: [String] = []

        for argument in command.arguments {
            let key = propertyName(argument)
            properties[key] = ["type": "string", "description": argument]
            required.append(key)
        }
        for argument in command.optionalArguments {
            properties[propertyName(argument)] = ["type": "string", "description": argument]
        }
        if !command.repeatingArguments.isEmpty {
            properties["arguments"] = [
                "type": "array",
                "items": ["type": "string"],
                "description": command.repeatingArguments.joined(separator: " ") + " values, in CLI order."
            ]
            if command.arguments.isEmpty, command.optionalArguments.isEmpty {
                required.append("arguments")
            }
        }
        for argument in command.trailingArguments {
            let key = propertyName(argument)
            properties[key] = ["type": "string", "description": argument]
            required.append(key)
        }
        if command.name == "help" {
            properties["command"] = [
                "type": "string",
                "description": "A command name, as in `tartelet help status`."
            ]
        }
        if command.words == ["analytics", "report"] {
            properties["report"] = [
                "type": "string",
                "description": "One cache or selective-execution hook report as JSON. MCP stdin is the transport, so the report travels here."
            ]
            required.append("report")
        }
        for flag in command.flags {
            properties[propertyName(flag.name)] = flagSchema(flag)
        }
        if let rest = command.rest {
            let key = propertyName(rest)
            properties[key] = [
                "type": "array",
                "items": ["type": "string"],
                "description": "The command after `--`, verbatim."
            ]
            required.append(key)
        }

        var schema: [String: Any] = [
            "type": "object",
            "properties": properties,
            "additionalProperties": false
        ]
        if !required.isEmpty {
            schema["required"] = required
        }
        return schema
    }

    /// Turns tool arguments into the argv the CLI would parse. Missing values are left out so the CLI reports usage.
    public static func argv(for command: ControlCommand, arguments: [String: Any]) -> [String] {
        var argv = command.words
        if command.name == "help", let text = string(arguments["command"]), !text.isEmpty {
            argv += text.split(separator: " ").map(String.init)
            return argv
        }
        for argument in command.arguments {
            if let value = string(value(arguments, named: argument)) {
                argv.append(value)
            }
        }
        for argument in command.optionalArguments {
            if let value = string(value(arguments, named: argument)) {
                argv.append(value)
            }
        }
        if !command.repeatingArguments.isEmpty {
            argv += strings(arguments["arguments"]) ?? []
        }
        for flag in command.flags {
            append(flag, from: arguments, onto: &argv)
        }
        for argument in command.trailingArguments {
            if let value = string(value(arguments, named: argument)) {
                argv.append(value)
            }
        }
        if let rest = command.rest, let values = strings(value(arguments, named: rest)), !values.isEmpty {
            argv.append("--")
            argv += values
        }
        return argv
    }

    public static func propertyName(_ raw: String) -> String {
        let trimmed = raw.hasPrefix("--") ? String(raw.dropFirst(2)) : raw
        let parts = trimmed.split(separator: "-")
        guard let first = parts.first else {
            return trimmed.lowercased()
        }
        return ([first.lowercased()] + parts.dropFirst().map { $0.capitalized }).joined()
    }

    private static func flagSchema(_ flag: ControlFlag) -> [String: Any] {
        var schema: [String: Any] = ["description": flag.summary]
        switch flag.kind {
        case .bool:
            schema["type"] = "boolean"
        case .count:
            schema["type"] = "integer"
            schema["minimum"] = flag.limits?.lowerBound ?? 0
            if let limits = flag.limits {
                schema["maximum"] = limits.upperBound
            }
        case .string:
            if flag.repeatable {
                schema["type"] = "array"
                schema["items"] = ["type": "string"]
            } else {
                schema["type"] = "string"
            }
        }
        return schema
    }

    private static func append(_ flag: ControlFlag, from arguments: [String: Any], onto argv: inout [String]) {
        let raw = value(arguments, named: flag.name) ?? arguments[flag.name]
        switch flag.kind {
        case .bool:
            if bool(raw) {
                argv.append(flag.name)
            }
        case .count:
            if let number = int(raw) {
                argv += [flag.name, String(number)]
            }
        case .string:
            if flag.repeatable {
                for item in strings(raw) ?? [] {
                    argv += [flag.name, item]
                }
            } else if let item = string(raw) {
                argv += [flag.name, item]
            }
        }
    }

    private static func value(_ arguments: [String: Any], named raw: String) -> Any? {
        arguments[propertyName(raw)] ?? arguments[raw] ?? arguments[raw.hasPrefix("--") ? raw : "--" + raw]
    }

    private static func string(_ value: Any?) -> String? {
        switch value {
        case let text as String:
            text
        case let number as Int:
            String(number)
        case let number as NSNumber:
            number.stringValue
        default:
            nil
        }
    }

    private static func strings(_ value: Any?) -> [String]? {
        if let items = value as? [Any] {
            return items.compactMap(string)
        }
        if let item = string(value) {
            return [item]
        }
        return nil
    }

    private static func int(_ value: Any?) -> Int? {
        switch value {
        case let number as Int:
            number
        case let number as NSNumber:
            number.intValue
        case let text as String:
            Int(text)
        default:
            nil
        }
    }

    private static func bool(_ value: Any?) -> Bool {
        switch value {
        case let flag as Bool:
            flag
        case let number as NSNumber:
            number.boolValue
        default:
            false
        }
    }
}
