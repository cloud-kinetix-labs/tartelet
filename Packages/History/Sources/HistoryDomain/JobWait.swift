import Foundation
import VirtualMachineDomain

/// One part of a job's wait. `seconds` is nil when the part cannot be determined; `unknownReason`
/// then says why.
public struct WaitPart: Equatable, Sendable {
    public let seconds: TimeInterval?
    public let unknownReason: String?

    public init(seconds: TimeInterval?, unknownReason: String? = nil) {
        self.seconds = seconds
        self.unknownReason = unknownReason
    }

    public static func known(_ seconds: TimeInterval) -> Self {
        Self(seconds: max(0, seconds), unknownReason: nil)
    }

    public static func unknown(_ reason: String) -> Self {
        Self(seconds: nil, unknownReason: reason)
    }
}

/// How one job's delay splits into upstream workflow wait, runner-pool queue wait, and VM
/// clone, boot and readiness overhead.
public struct JobWait: Equatable, Sendable {
    public let delaySeconds: TimeInterval?
    public let upstream: WaitPart
    public let queue: WaitPart
    public let provisioning: WaitPart

    public init(delaySeconds: TimeInterval?, upstream: WaitPart, queue: WaitPart, provisioning: WaitPart) {
        self.delaySeconds = delaySeconds
        self.upstream = upstream
        self.queue = queue
        self.provisioning = provisioning
    }
}

/// Splits each job's wait using sibling jobs in the same run and this host's lifecycle events.
public enum JobWaitDecomposition {
    public static let notStarted = "job has not started"
    public static let notHere = "job did not run on this host"
    public static let noLifecycle = "no lifecycle events for this runner"
    public static let beforeRecording = "lifecycle events were not recorded yet"
    public static let noRunner = "job has no runner name"

    public static func wait(
        for job: JobRecord,
        siblings: [JobRecord],
        lifecycle: [LifecycleRecord],
        recordingSince: Date
    ) -> JobWait {
        guard let startedAt = job.startedAt else {
            return JobWait(
                delaySeconds: nil,
                upstream: .unknown(notStarted),
                queue: .unknown(notStarted),
                provisioning: .unknown(notStarted)
            )
        }
        let delay = max(0, startedAt.timeIntervalSince(job.createdAt))
        let runCreated = siblings.map(\.createdAt).min() ?? job.createdAt
        let upstream = WaitPart.known(job.createdAt.timeIntervalSince(runCreated))
        guard job.ranHere else {
            return JobWait(
                delaySeconds: delay, upstream: upstream, queue: .unknown(notHere), provisioning: .unknown(notHere)
            )
        }
        guard let runner = job.runnerName, !runner.isEmpty else {
            return JobWait(
                delaySeconds: delay, upstream: upstream, queue: .unknown(noRunner), provisioning: .unknown(noRunner)
            )
        }
        if startedAt < recordingSince {
            return JobWait(
                delaySeconds: delay, upstream: upstream,
                queue: .unknown(beforeRecording), provisioning: .unknown(beforeRecording)
            )
        }
        guard let cycle = cycle(for: runner, startedAt: startedAt, lifecycle: lifecycle) else {
            return JobWait(
                delaySeconds: delay, upstream: upstream,
                queue: .unknown(noLifecycle), provisioning: .unknown(noLifecycle)
            )
        }
        let eligible = job.createdAt
        let readyAt = cycle.launchedAt ?? cycle.startedAt
        let provisionBegin = cycle.admittedAt
        let provisioning: TimeInterval
        if readyAt <= eligible {
            provisioning = 0
        } else {
            provisioning = max(0, min(startedAt, readyAt).timeIntervalSince(max(eligible, provisionBegin)))
        }
        let queue = max(0, delay - provisioning)
        return JobWait(
            delaySeconds: delay, upstream: upstream, queue: .known(queue), provisioning: .known(provisioning)
        )
    }

    public static func waits(in ledger: JobHistoryLedger) -> [Int: JobWait] {
        let grouped = Dictionary(grouping: ledger.jobs) { RunKey($0) }
        var result: [Int: JobWait] = [:]
        for job in ledger.jobs {
            result[job.jobID] = wait(
                for: job,
                siblings: grouped[RunKey(job)] ?? [job],
                lifecycle: ledger.lifecycle,
                recordingSince: ledger.recordingSince
            )
        }
        return result
    }
}

private extension JobWaitDecomposition {
    struct Cycle {
        var admittedAt: Date
        var startedAt: Date
        var launchedAt: Date?
    }

    struct RunKey: Hashable {
        var repository: String
        var runID: Int
        var runAttempt: Int

        init(_ job: JobRecord) {
            repository = job.repository
            runID = job.runID
            runAttempt = job.runAttempt
        }
    }

    /// The guest cycle whose runner could have taken the job: admitted and started at or before
    /// `startedAt`, and not yet exited.
    static func cycle(for runner: String, startedAt: Date, lifecycle: [LifecycleRecord]) -> Cycle? {
        var admittedAt: Date?
        var started: Date?
        var launchedAt: Date?
        var exitedAt: Date?
        for record in lifecycle where record.event.slot == runner {
            if record.date > startedAt, started != nil {
                break
            }
            switch record.event.kind {
            case .admitted:
                admittedAt = record.date
                started = nil
                launchedAt = nil
                exitedAt = nil
            case .started:
                started = record.date
                launchedAt = nil
            case .runnerLaunched:
                launchedAt = record.date
            case .exited, .deleted, .deleteFailed, .cloneFailed:
                if record.date <= startedAt {
                    exitedAt = record.date
                    started = nil
                    launchedAt = nil
                    admittedAt = nil
                }
            default:
                break
            }
        }
        guard let started, exitedAt == nil || (exitedAt ?? startedAt) > startedAt else {
            return nil
        }
        return Cycle(admittedAt: admittedAt ?? started, startedAt: started, launchedAt: launchedAt)
    }
}
