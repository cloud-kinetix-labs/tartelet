import Foundation
import VirtualMachineDomain

/// One attempt of one GitHub job that a pool could take. Holds timing and routing only: no job
/// name, steps, output, commit, command arguments or credentials. A re-run is a new job ID.
public struct JobRecord: Codable, Equatable, Sendable {
    public let repository: String
    public let jobID: Int
    public let runID: Int
    public let runAttempt: Int
    public let workflow: String?
    /// Nil when the job's labels fit both pools and no runner of this host took it.
    public let pool: RunnerPool?
    /// Whether one of this host's runners ran it, rather than another worker with the same labels.
    public let ranHere: Bool
    public let status: JobStatus
    public let conclusion: String?
    public let createdAt: Date
    public let startedAt: Date?
    public let completedAt: Date?
    public let runnerName: String?

    public init(
        repository: String,
        jobID: Int,
        runID: Int,
        runAttempt: Int,
        workflow: String?,
        pool: RunnerPool?,
        ranHere: Bool,
        status: JobStatus,
        conclusion: String?,
        createdAt: Date,
        startedAt: Date?,
        completedAt: Date?,
        runnerName: String?
    ) {
        self.repository = repository
        self.jobID = jobID
        self.runID = runID
        self.runAttempt = runAttempt
        self.workflow = workflow
        self.pool = pool
        self.ranHere = ranHere
        self.status = status
        self.conclusion = conclusion
        self.createdAt = createdAt
        self.startedAt = startedAt
        self.completedAt = completedAt
        self.runnerName = runnerName
    }

    public var outcome: AttemptOutcome {
        switch status {
        case .queued:
            return .queued
        case .inProgress:
            return .running
        case .completed:
            switch conclusion {
            case "success":
                return .succeeded
            case "failure", "timed_out", "startup_failure":
                return .failed
            case "cancelled":
                return .cancelled
            case "skipped":
                return .skipped
            default:
                return .other
            }
        }
    }

    /// Seconds a runner was occupied, when GitHub reported both ends.
    var occupiedSeconds: TimeInterval? {
        guard let startedAt, let completedAt else {
            return nil
        }
        return completedAt.timeIntervalSince(startedAt)
    }
}

public enum JobStatus: String, Codable, Sendable {
    case queued
    case inProgress = "in_progress"
    case completed

    /// GitHub's waiting, requested and pending states are all still queued.
    public init(gitHubStatus: String) {
        self = JobStatus(rawValue: gitHubStatus) ?? .queued
    }
}

public enum AttemptOutcome: String, CaseIterable, Codable, Sendable {
    case queued
    case running
    case succeeded
    case failed
    case cancelled
    case skipped
    case other
}

/// A fleet lifecycle event stamped with when it happened and which pool it belongs to.
public struct LifecycleRecord: Codable, Equatable, Sendable {
    public let date: Date
    public let pool: RunnerPool
    public let event: VirtualMachineLifecycleEvent

    public init(date: Date, pool: RunnerPool, event: VirtualMachineLifecycleEvent) {
        self.date = date
        self.pool = pool
        self.event = event
    }
}

extension VirtualMachineLifecycleEvent: Codable {
    private enum CodingKeys: String, CodingKey {
        case kind
        case slot
        case template
        case detail
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            kind: try container.decode(Kind.self, forKey: .kind),
            slot: try container.decodeIfPresent(String.self, forKey: .slot),
            template: try container.decode(String.self, forKey: .template),
            detail: try container.decodeIfPresent(String.self, forKey: .detail)
        )
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(kind, forKey: .kind)
        try container.encodeIfPresent(slot, forKey: .slot)
        try container.encode(template, forKey: .template)
        try container.encodeIfPresent(detail, forKey: .detail)
    }
}

public struct ImportSummary: Codable, Equatable, Sendable {
    public let date: Date
    public let outcome: ImportOutcome

    public init(date: Date, outcome: ImportOutcome) {
        self.date = date
        self.outcome = outcome
    }
}

public enum ImportOutcome: Codable, Equatable, Sendable {
    case complete
    case partial([RepositoryProblem])
    case permissionNotGranted
    case failed(String)
}

public struct RepositoryProblem: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case notFound
        case permissionNotGranted
        /// A page could not be read; the repository's coverage was not extended.
        case incomplete
        /// GitHub returned fewer runs than it counted, so older runs are missing.
        case truncated
    }

    public let repository: String
    public let kind: Kind

    public init(repository: String, kind: Kind) {
        self.repository = repository
        self.kind = kind
    }
}
