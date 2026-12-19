import Foundation

public struct SlotError: LocalizedError, Equatable {
    public enum Code: String, CaseIterable, Sendable {
        case invalidSplit
        case notFound
        case ambiguous
        case reservedName
        case invalidName
        case roleInUse
        case notMacOS
        case notManaged
        case planPending
        case seatOutsidePlan
        case noPlan
        case notInPlan
        case alreadyInPlan
        case planChanged
        case generationConflict
        case planUnwritable
        case storeUnreadable
    }

    public var code: Code
    public var message: String
    /// The plan generation in force when a guarded write was refused.
    public var generation: Int?

    public init(_ code: Code, _ message: String, generation: Int? = nil) {
        self.code = code
        self.message = message
        self.generation = generation
    }

    public var errorDescription: String? {
        message
    }
}

/// What the app knows about its slots at one moment.
public struct SlotObservation: Sendable {
    public var directory: String
    public var config: SlotsConfig
    public var plan: SlotPlan?
    public var inventory: SlotInventory
    /// The plan judged against what runs. Once its generation has settled the app no longer acts on it, so what changed
    /// since is reported as notes and the state stays settled.
    public var assessment: SlotAssessment?
    /// The role VMs as Tartelet lists them, by role name.
    public var machines: [String: ManualMachine]
    /// Tart machines left off the VM list because a launcher VM claims their name.
    public var hidden: [HiddenMachine] = []
    public var now: Date
    public var dryRun = false
    /// Unexpected-stop restart state by role name, for roles that have it turned on or still have attempts recorded.
    public var restarts: [String: SlotRestartState] = [:]

    public var isCarriedOut: Bool {
        plan.map { $0.generation <= config.settledGeneration } ?? false
    }
}

/// The attempts a role has used since it last stayed running for the stable window, and when its latest restart began.
struct SlotRestartStreak: Equatable {
    var attempts: Int
    var startedAt: Date
}

/// One role's restart after an unexpected stop.
public struct SlotRestartState: Equatable, Sendable {
    public var attempts: Int
    public var nextAt: Date
    public var blocked: Bool
    public var reason: String?
    public var code: SlotBlock.Code?

    public init(
        attempts: Int, nextAt: Date, blocked: Bool = false, reason: String? = nil, code: SlotBlock.Code? = nil
    ) {
        self.attempts = attempts
        self.nextAt = nextAt
        self.blocked = blocked
        self.reason = reason
        self.code = code
    }
}

/// One restart attempt, reported on the events stream.
public struct SlotRestartAttempt: Equatable, Sendable {
    public var name: String
    public var attempt: Int
    public var limit: Int
    public var outcome: String

    public init(name: String, attempt: Int, limit: Int, outcome: String) {
        self.name = name
        self.attempt = attempt
        self.limit = limit
        self.outcome = outcome
    }
}
