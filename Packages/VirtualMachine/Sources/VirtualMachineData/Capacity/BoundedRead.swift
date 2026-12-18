import Foundation
import VirtualMachineDomain

/// Runs one read, giving up with `timeout` once its limit passes. The read is cancelled, which stops its process,
/// but never awaited: a process that ignores the stop cannot hold the caller.
func boundedRead<Value>(_ timeout: HostReadTimedOut, _ operation: @escaping () async throws -> Value) async throws -> Value {
    let gate = BoundedRead<Value>()
    let limit = timeout.timeout
    return try await withTaskCancellationHandler {
        try await withCheckedThrowingContinuation { continuation in
            gate.start(
                continuation,
                work: Task { gate.finish(await Result(catching: operation)) },
                timer: Task {
                    try? await Task.sleep(for: limit)
                    gate.finish(.failure(timeout))
                }
            )
        }
    } onCancel: {
        gate.finish(.failure(CancellationError()))
    }
}

/// A file system call can block on a volume behind a macOS prompt. It runs on one serial queue, off the concurrency
/// pool, so a stuck call holds one thread however often a read is repeated; later calls wait and time out by name.
func boundedFileRead<Value>(_ timeout: HostReadTimedOut, _ body: @escaping () -> Value) async throws -> Value {
    try await boundedRead(timeout) {
        await withCheckedContinuation { continuation in
            fileReadQueue.async {
                continuation.resume(returning: body())
            }
        }
    }
}

private let fileReadQueue = DispatchQueue(label: "VirtualMachineData.fileReads", qos: .utility)

/// Resumes a bounded read once, with whichever of the read and its timer finishes first, then cancels the other.
private final class BoundedRead<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Value, Error>?
    private var tasks: [Task<Void, Never>] = []
    private var early: Result<Value, Error>?
    private var isDone = false

    func start(_ continuation: CheckedContinuation<Value, Error>, work: Task<Void, Never>, timer: Task<Void, Never>) {
        let resolved: Result<Value, Error>? = lock.withLock {
            tasks = [work, timer]
            if let early {
                return early
            }
            self.continuation = continuation
            return nil
        }
        if let resolved {
            work.cancel()
            timer.cancel()
            continuation.resume(with: resolved)
        }
    }

    func finish(_ result: Result<Value, Error>) {
        let (continuation, tasks): (CheckedContinuation<Value, Error>?, [Task<Void, Never>]) = lock.withLock {
            guard !isDone else {
                return (nil, [])
            }
            isDone = true
            guard let continuation = self.continuation else {
                // Cancelled or finished before the continuation was stored; `start` resumes with this.
                early = result
                return (nil, [])
            }
            self.continuation = nil
            return (continuation, self.tasks)
        }
        tasks.forEach { $0.cancel() }
        continuation?.resume(with: result)
    }
}

private extension Result where Failure == Error {
    init(catching body: () async throws -> Success) async {
        do {
            self = .success(try await body())
        } catch {
            self = .failure(error)
        }
    }
}
