import Foundation
import HistoryDomain

/// In-memory record of long-running operations the app is carrying out, and the most recent finished ones.
@MainActor
final class OperationLog {
    struct Operation: Equatable {
        var id: String
        var kind: String
        var state: String
        var startedAt: Date
        var outcome: String?
        var slotsGeneration: Int?
        var poolAction: String?
    }

    static let running = "running"
    static let finished = "finished"
    static let succeeded = "succeeded"
    static let failed = "failed"
    static let replaced = "replaced"

    let finishedRetention: Int
    private let now: () -> Date
    private var operations: [Operation] = []
    var historyImport: Task<JobHistoryImportSummary, Never>?
    var historyImportID: String?
    var historyImportSummary: JobHistoryImportSummary?

    init(finishedRetention: Int = 20, now: @escaping () -> Date = Date.init) {
        self.finishedRetention = max(1, finishedRetention)
        self.now = now
    }

    func start(kind: String, slotsGeneration: Int? = nil, poolAction: String? = nil) -> Operation {
        let operation = Operation(
            id: UUID().uuidString.lowercased(),
            kind: kind,
            state: Self.running,
            startedAt: now(),
            outcome: nil,
            slotsGeneration: slotsGeneration,
            poolAction: poolAction
        )
        operations.append(operation)
        trimFinished()
        return operation
    }

    func finish(_ id: String, outcome: String) {
        guard let index = operations.firstIndex(where: { $0.id == id && $0.state == Self.running }) else {
            return
        }
        operations[index].state = Self.finished
        operations[index].outcome = outcome
        trimFinished()
    }

    func running(kind: String) -> Operation? {
        operations.last { $0.kind == kind && $0.state == Self.running }
    }

    func operation(id: String) -> Operation? {
        operations.first { $0.id == id }
    }

    func listed(all: Bool) -> [Operation] {
        let running = operations.filter { $0.state == Self.running }
        guard all else {
            return running
        }
        let finished = Array(operations.filter { $0.state == Self.finished }.suffix(finishedRetention))
        return running + finished
    }

    private func trimFinished() {
        let finished = operations.filter { $0.state == Self.finished }
        guard finished.count > finishedRetention else {
            return
        }
        let drop = Set(finished.prefix(finished.count - finishedRetention).map(\.id))
        operations.removeAll { drop.contains($0.id) }
    }
}
