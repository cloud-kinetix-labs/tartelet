import ControlProtocol
import Foundation

/// `hooks list|set|remove|test`, and the live runs that follow documented lifecycle events.
@MainActor
final class HookCommands {
    let app: ControlAppInfo
    let store: HookStore
    let timeLimit: TimeInterval
    let redactor: () -> SecretRedactor
    var emit: (String, [String: String]) -> Void
    let latestEvent: (String) -> ControlEvent?

    init(
        app: ControlAppInfo,
        store: HookStore,
        timeLimit: TimeInterval = TimeInterval(ControlCommands.hookTimeLimitSeconds),
        redactor: @escaping () -> SecretRedactor,
        emit: @escaping (String, [String: String]) -> Void = { _, _ in },
        latestEvent: @escaping (String) -> ControlEvent?
    ) {
        self.app = app
        self.store = store
        self.timeLimit = timeLimit
        self.redactor = redactor
        self.emit = emit
        self.latestEvent = latestEvent
    }

    func handle(_ invocation: ControlInvocation, readOnly: Bool = false) async -> Data {
        switch invocation.command.words {
        case ["hooks", "list"]:
            return reply(ListProjection(hooks: store.list().map { HookProjection($0, hidingText: readOnly) }))
        case ["hooks", "set"]:
            return set(invocation)
        case ["hooks", "remove"]:
            return remove(invocation)
        case ["hooks", "test"]:
            return await test(invocation)
        default:
            return ControlJSON.failure(.usage, code: "usage", message: "\(invocation.command.name) is not answered by this app", app: app)
        }
    }

    /// Runs the saved hook for this event, if any. Failures stay inside the hook run.
    func consider(_ event: ControlEvent) {
        guard ControlCommands.hookEvents.contains(event.type), store.record(for: event.type) != nil else {
            return
        }
        Task { @MainActor in
            _ = await self.run(event: event, reason: "event")
        }
    }

    private func set(_ invocation: ControlInvocation) -> Data {
        let event = invocation.arguments[0]
        let command = invocation.arguments[1]
        guard ControlCommands.hookEvents.contains(event) else {
            return unknown(event)
        }
        guard !command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return ControlJSON.failure(.usage, code: "usage", message: "hooks set needs a command", app: app)
        }
        do {
            try store.set(event: event, command: command)
            return reply(SetProjection(event: event, command: command))
        } catch {
            return ControlJSON.failure(.refused, code: "unwritable", message: error.localizedDescription, app: app)
        }
    }

    private func remove(_ invocation: ControlInvocation) -> Data {
        let event = invocation.arguments[0]
        guard ControlCommands.hookEvents.contains(event) else {
            return unknown(event)
        }
        do {
            let removed = try store.remove(event: event)
            return reply(RemoveProjection(event: event, removed: removed))
        } catch {
            return ControlJSON.failure(.refused, code: "unwritable", message: error.localizedDescription, app: app)
        }
    }

    private func test(_ invocation: ControlInvocation) async -> Data {
        let event = invocation.arguments[0]
        guard ControlCommands.hookEvents.contains(event) else {
            return unknown(event)
        }
        guard let record = store.record(for: event) else {
            return ControlJSON.failure(
                .refused, code: "notFound",
                message: "No hook is saved for \(event). `tartelet hooks list` shows the saved hooks.",
                app: app
            )
        }
        let sample = latestEvent(event) ?? ControlEvent(seq: nil, type: event, timestamp: Date(), data: [:], oldestSeq: nil)
        let outcome = await run(event: sample, reason: "test")
        return reply(TestProjection(
            event: event, command: record.command, exit: Int(outcome.exit), output: outcome.output,
            durationMs: outcome.durationMs, timedOut: outcome.timedOut
        ))
    }

    @discardableResult
    private func run(event: ControlEvent, reason: String) async -> HookProcess.Outcome {
        guard let record = store.record(for: event.type) else {
            return HookProcess.Outcome(exit: 1, output: "", durationMs: 0, timedOut: false)
        }
        let outcome = await HookProcess.run(
            command: record.command, environment: environment(for: event), timeout: timeLimit
        )
        let redacted = redactor().redact(outcome.output)
        let finished = HookStore.Result(
            exit: outcome.exit, durationMs: outcome.durationMs, timedOut: outcome.timedOut,
            output: redacted, finishedAt: Date()
        )
        store.saveResult(event: event.type, result: finished)
        emit("hookRan", [
            "event": event.type,
            "exit": String(outcome.exit),
            "durationMs": String(outcome.durationMs),
            "timedOut": outcome.timedOut ? "true" : "false",
            "reason": reason
        ])
        return HookProcess.Outcome(exit: outcome.exit, output: redacted, durationMs: outcome.durationMs, timedOut: outcome.timedOut)
    }

    private func environment(for event: ControlEvent) -> [String: String] {
        let source = ProcessInfo.processInfo.environment
        var environment: [String: String] = [:]
        for key in ["PATH", "HOME", "USER", "LOGNAME", "SHELL", "LANG", "LC_ALL", "LC_CTYPE", "TMPDIR"] {
            if let value = source[key], !value.isEmpty {
                environment[key] = value
            }
        }
        if environment["PATH"] == nil {
            environment["PATH"] = "/usr/bin:/bin:/usr/sbin:/sbin"
        }
        let home = environment["HOME"] ?? NSHomeDirectory()
        let extra = ["\(home)/.local/bin", "/opt/homebrew/bin", "/usr/local/bin"]
        let existing = (environment["PATH"] ?? "").split(separator: ":").map(String.init)
        environment["PATH"] = (extra + existing).joined(separator: ":")

        let secrets = redactor()
        environment["TARTELET_HOOK_EVENT"] = event.type
        if let seq = event.seq {
            environment["TARTELET_HOOK_SEQ"] = String(seq)
        }
        let formatter = ISO8601DateFormatter()
        environment["TARTELET_HOOK_TIMESTAMP"] = formatter.string(from: event.timestamp)
        for (key, value) in event.data {
            environment[Self.variable(for: key)] = secrets.redact(value)
        }
        return environment
    }

    static func variable(for key: String) -> String {
        let mapped = key.uppercased().map { character -> Character in
            character.isLetter || character.isNumber ? character : "_"
        }
        return "TARTELET_HOOK_" + String(mapped)
    }

    private func unknown(_ event: String) -> Data {
        ControlJSON.failure(
            .usage, code: "unknownEvent",
            message: "\(event) is not a documented hook event. Use one of: \(ControlCommands.hookEvents.joined(separator: ", ")).",
            app: app
        )
    }

    private func reply(_ result: some Encodable) -> Data {
        ControlJSON.line(ControlReply(app: app, result: result))
    }
}

/// A hook's command and what it printed can hold a token, so a read-only caller sees which hooks exist and how their
/// last run ended, not those two.
private let hiddenFromReadOnly = "[not shown to read-only callers]"

private struct ListProjection: Encodable {
    var hooks: [HookProjection]
}

private struct HookProjection: Encodable {
    var event: String
    var command: String
    var lastResult: ResultProjection?

    init(_ record: HookStore.Record, hidingText: Bool = false) {
        event = record.event
        command = hidingText ? hiddenFromReadOnly : record.command
        lastResult = record.lastResult.map { result in
            var projection = ResultProjection(result)
            if hidingText {
                projection.output = hiddenFromReadOnly
            }
            return projection
        }
    }
}

private struct ResultProjection: Encodable {
    var exit: Int32
    var durationMs: Int
    var timedOut: Bool
    var output: String
    var finishedAt: Date

    init(_ result: HookStore.Result) {
        exit = result.exit
        durationMs = result.durationMs
        timedOut = result.timedOut
        output = result.output
        finishedAt = result.finishedAt
    }
}

private struct SetProjection: Encodable {
    var event: String
    var command: String
}

private struct RemoveProjection: Encodable {
    var event: String
    var removed: Bool
}

private struct TestProjection: Encodable {
    var event: String
    var command: String
    var exit: Int
    var output: String
    var durationMs: Int
    var timedOut: Bool
}
