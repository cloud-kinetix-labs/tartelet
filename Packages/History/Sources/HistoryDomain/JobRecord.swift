import Foundation
import VirtualMachineDomain

/// One step of a GitHub job: name, number, status, conclusion and timings. No command, log or output.
public struct JobStepRecord: Codable, Equatable, Sendable {
    public let name: String
    public let number: Int
    public let status: String
    public let conclusion: String?
    public let startedAt: Date?
    public let completedAt: Date?
    /// Seconds from start to end, when GitHub reported both.
    public let durationSeconds: TimeInterval?

    public init(
        name: String,
        number: Int,
        status: String,
        conclusion: String?,
        startedAt: Date?,
        completedAt: Date?,
        durationSeconds: TimeInterval? = nil
    ) {
        self.name = name
        self.number = number
        self.status = status
        self.conclusion = conclusion
        self.startedAt = startedAt
        self.completedAt = completedAt
        if let durationSeconds {
            self.durationSeconds = durationSeconds
        } else if let startedAt, let completedAt {
            self.durationSeconds = max(0, completedAt.timeIntervalSince(startedAt))
        } else {
            self.durationSeconds = nil
        }
    }
}

/// One slow test kept from a JUnit report: the test name and how long it ran.
public struct JobSlowTest: Codable, Equatable, Sendable {
    public let name: String
    public let durationSeconds: Double

    public init(name: String, durationSeconds: Double) {
        self.name = name
        self.durationSeconds = durationSeconds
    }
}

/// Counts and names from a JUnit XML report. Failure messages and raw XML are never stored.
public struct JobTestRecord: Codable, Equatable, Sendable {
    public let total: Int
    public let passed: Int
    public let failed: Int
    public let skipped: Int
    public let failing: [String]
    public let slowest: [JobSlowTest]

    public init(total: Int, passed: Int, failed: Int, skipped: Int, failing: [String], slowest: [JobSlowTest]) {
        self.total = total
        self.passed = passed
        self.failed = failed
        self.skipped = skipped
        self.failing = failing
        self.slowest = slowest
    }
}

/// One attempt of one GitHub job that a pool could take. Holds timing, routing, the job name,
/// requested labels, step timings and a JUnit summary when one was imported. No output, commit,
/// command arguments or credentials. A re-run is a new job ID. `tests` is nil when the job had no
/// JUnit artifact.
public struct JobRecord: Codable, Equatable, Sendable {
    public let repository: String
    public let jobID: Int
    public let runID: Int
    public let runAttempt: Int
    public let workflow: String?
    public let name: String?
    /// Labels the job requested. Empty on records saved before labels were kept.
    public let labels: [String]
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
    public let steps: [JobStepRecord]
    /// Nil when import found no JUnit XML artifact for this job.
    public let tests: JobTestRecord?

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
        runnerName: String?,
        name: String? = nil,
        labels: [String] = [],
        steps: [JobStepRecord] = [],
        tests: JobTestRecord? = nil
    ) {
        self.repository = repository
        self.jobID = jobID
        self.runID = runID
        self.runAttempt = runAttempt
        self.workflow = workflow
        self.name = name
        self.labels = labels
        self.pool = pool
        self.ranHere = ranHere
        self.status = status
        self.conclusion = conclusion
        self.createdAt = createdAt
        self.startedAt = startedAt
        self.completedAt = completedAt
        self.runnerName = runnerName
        self.steps = steps
        self.tests = tests
    }

    private enum CodingKeys: String, CodingKey {
        case repository, jobID, runID, runAttempt, workflow, name, labels, pool, ranHere
        case status, conclusion, createdAt, startedAt, completedAt, runnerName, steps, tests
    }

    /// Files saved before job names, labels, steps and tests existed still load.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        repository = try container.decode(String.self, forKey: .repository)
        jobID = try container.decode(Int.self, forKey: .jobID)
        runID = try container.decode(Int.self, forKey: .runID)
        runAttempt = try container.decode(Int.self, forKey: .runAttempt)
        workflow = try container.decodeIfPresent(String.self, forKey: .workflow)
        name = try container.decodeIfPresent(String.self, forKey: .name)
        labels = try container.decodeIfPresent([String].self, forKey: .labels) ?? []
        pool = try container.decodeIfPresent(RunnerPool.self, forKey: .pool)
        ranHere = try container.decode(Bool.self, forKey: .ranHere)
        status = try container.decode(JobStatus.self, forKey: .status)
        conclusion = try container.decodeIfPresent(String.self, forKey: .conclusion)
        createdAt = try container.decode(Date.self, forKey: .createdAt)
        startedAt = try container.decodeIfPresent(Date.self, forKey: .startedAt)
        completedAt = try container.decodeIfPresent(Date.self, forKey: .completedAt)
        runnerName = try container.decodeIfPresent(String.self, forKey: .runnerName)
        steps = try container.decodeIfPresent([JobStepRecord].self, forKey: .steps) ?? []
        tests = try container.decodeIfPresent(JobTestRecord.self, forKey: .tests)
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
    public var occupiedSeconds: TimeInterval? {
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
        self = Self(rawValue: gitHubStatus) ?? .queued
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
