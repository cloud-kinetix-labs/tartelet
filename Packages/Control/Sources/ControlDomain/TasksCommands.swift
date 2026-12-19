import ControlProtocol
import Foundation

/// `tartelet tasks` and `tartelet tasks status`: read-only views of the operation log.
@MainActor
struct TasksCommands {
    let app: ControlAppInfo
    let operations: OperationLog

    func handle(_ invocation: ControlInvocation) -> Data {
        switch invocation.command.words {
        case ["tasks"]:
            return reply(TasksProjection(
                operations: operations.listed(all: invocation.switches.contains("--all")).map(OperationProjection.init),
                finishedRetention: operations.finishedRetention
            ))
        case ["tasks", "status"]:
            let id = invocation.arguments[0]
            guard let operation = operations.operation(id: id) else {
                return ControlJSON.failure(
                    .usage, code: "notFound",
                    message: "No operation has id \(id). `tartelet tasks --all` lists recent finished operations.",
                    app: app
                )
            }
            return reply(OperationProjection(operation))
        default:
            return ControlJSON.failure(.usage, code: "usage", message: "\(invocation.command.name) is not answered by this app", app: app)
        }
    }

    private func reply(_ result: some Encodable) -> Data {
        ControlJSON.line(ControlReply(app: app, result: result))
    }
}

struct TasksProjection: Encodable {
    var operations: [OperationProjection]
    var finishedRetention: Int
}

struct OperationProjection: Encodable {
    var id: String
    var kind: String
    var state: String
    var startedAt: Date
    var outcome: String?

    init(_ operation: OperationLog.Operation) {
        id = operation.id
        kind = operation.kind
        state = operation.state
        startedAt = operation.startedAt
        outcome = operation.outcome
    }
}
