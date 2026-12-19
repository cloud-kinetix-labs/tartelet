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
    /// Non-secret arguments: parsed flags and values when the line parsed, otherwise a redacted tail that never
    /// keeps an `auth set` secret pasted on the command line.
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
        return redactor.redact(tail)
    }

    private static func fromInvocation(_ invocation: ControlInvocation) -> [String] {
        var values = invocation.arguments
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
                values.append(value)
            }
        }
        if !invocation.rest.isEmpty {
            values.append("--")
            values.append(contentsOf: invocation.rest)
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
