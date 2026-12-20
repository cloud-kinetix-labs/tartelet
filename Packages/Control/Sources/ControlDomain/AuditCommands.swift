import ControlProtocol
import Foundation

/// `tartelet audit`: reads the write record. The command itself is not a write.
@MainActor
struct AuditCommands {
    let auditLog: AuditLog
    let app: ControlAppInfo

    func handle(_ invocation: ControlInvocation) -> Data {
        let since: Date?
        if let raw = invocation.strings["--since"]?.first {
            guard let parsed = Self.parseTime(raw) else {
                return ControlJSON.failure(
                    .usage, code: "usage",
                    message: "--since needs an ISO 8601 timestamp. Usage: tartelet \(invocation.command.usage)",
                    app: app
                )
            }
            since = parsed
        } else {
            since = nil
        }
        let entries = auditLog.query(last: invocation.counts["--last"], since: since)
        return ControlJSON.line(ControlReply(app: app, result: AuditProjection(entries: entries, retention: auditLog.retention)))
    }

    static func parseTime(_ raw: String) -> Date? {
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = fractional.date(from: raw) {
            return date
        }
        let basic = ISO8601DateFormatter()
        basic.formatOptions = [.withInternetDateTime]
        return basic.date(from: raw)
    }
}

enum AuditArguments {
    static let notRecorded = "[not recorded]"

    /// Non-secret arguments: parsed flags and values when the line parsed, otherwise a redacted tail that never
    /// keeps an `auth set` secret pasted on the command line. What a command tells the guest or the host to run is free
    /// text that can hold a token, and `audit` is readable by read-only callers, so only what it acts on is recorded.
    static func recorded(
        argv: [String], command: ControlCommand, invocation: ControlInvocation?, redactor: SecretRedactor
    ) -> [String] {
        if let invocation {
            return redactor.redact(fromInvocation(invocation))
        }
        let tail = Array(argv.dropFirst(command.words.count))
        if command.words.first == "auth" {
            return redactor.redact(authSafe(tail, command: command))
        }
        if carriesFreeText(command) {
            return redactor.redact(nameOnly(tail, command: command))
        }
        return redactor.redact(tail)
    }

    /// Commands whose arguments hold a command line: what `vm exec` runs, a hook's command, a launcher's start, stop
    /// and status commands.
    private static func carriesFreeText(_ command: ControlCommand) -> Bool {
        [["vm", "exec"], ["hooks", "set"], ["vm", "launcher"]].contains(command.words)
    }

    /// A line that did not parse keeps its first word only when that is plainly a VM name or an event type.
    private static func nameOnly(_ tail: [String], command: ControlCommand) -> [String] {
        guard let first = tail.first else {
            return []
        }
        let isName = command.words == ["hooks", "set"]
            ? ControlCommands.hookEvents.contains(first)
            : !first.hasPrefix("-") && !first.contains(where: \.isWhitespace)
        let kept = isName ? [first] : []
        return tail.count > kept.count ? kept + [notRecorded] : kept
    }

    private static func fromInvocation(_ invocation: ControlInvocation) -> [String] {
        var values = invocation.arguments
        if invocation.command.words == ["hooks", "set"], values.count > 1 {
            values[1] = notRecorded
        }
        for flag in invocation.command.flags {
            if invocation.switches.contains(flag.name) {
                values.append(flag.name)
            }
            if let count = invocation.counts[flag.name] {
                values.append(flag.name)
                values.append(String(count))
            }
            for value in invocation.strings[flag.name] ?? [] {
                values.append(flag.name)
                values.append(flag.value == "COMMAND" ? notRecorded : value)
            }
        }
        if !invocation.rest.isEmpty {
            values.append("--")
            if invocation.command.words == ["vm", "exec"] {
                values.append(invocation.rest[0])
                if invocation.rest.count > 1 {
                    values.append(notRecorded)
                }
            } else {
                values.append(contentsOf: invocation.rest)
            }
        }
        return values
    }

    private static func authSafe(_ tail: [String], command: ControlCommand) -> [String] {
        let names = Set(AuthCommandsNames.credentials)
        var kept: [String] = []
        var index = 0
        while index < tail.count {
            let token = tail[index]
            if names.contains(token) || command.flags.contains(where: { $0.name == token && $0.kind == .bool }) {
                kept.append(token)
            } else if token == "--env", index + 1 < tail.count {
                kept.append(token)
                kept.append(tail[index + 1])
                index += 1
            } else if token.hasPrefix("--") {
                kept.append(token)
            }
            index += 1
        }
        return kept
    }
}

/// Credential names `auth` accepts, without pulling AuthCommands into argument recording.
private enum AuthCommandsNames {
    static let credentials = [
        "gitHub.appID", "gitHub.privateKey",
        "macOS.sshUsername", "macOS.sshPassword",
        "linux.sshUsername", "linux.sshPassword"
    ]
}
