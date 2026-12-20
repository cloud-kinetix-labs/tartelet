import Foundation

public enum SlotRoleState: Equatable, Sendable {
    case running
    case stopped
    case starting
    case stopping
    /// Its state cannot be read, so it may hold a seat.
    case unavailable(String)

    public var holdsSeat: Bool {
        self != .stopped
    }
}

public struct SlotRoleObservation: Equatable, Sendable {
    public var name: String
    public var state: SlotRoleState

    public init(name: String, state: SlotRoleState) {
        self.name = name
        self.state = state
    }
}

/// A start or stop the app tried and could not do. It is retried at `retryAt`, never forced.
public struct SlotFailure: Equatable, Sendable {
    public enum Action: String, Sendable {
        case start
        case stop
    }

    public var action: Action
    public var code: SlotBlock.Code
    public var message: String
    public var retryAt: Date

    public init(action: Action, code: SlotBlock.Code, message: String, retryAt: Date) {
        self.action = action
        self.code = code
        self.message = message
        self.retryAt = retryAt
    }
}

/// Everything the planner judges a plan against, read at one moment.
public struct SlotInventory: Equatable, Sendable {
    public var seats: Int
    /// Every role, in or out of the plan.
    public var roles: [SlotRoleObservation]
    public var pool: ExternalPoolReading
    /// macOS guests the host runs, whoever started them; nil when the host cannot tell.
    public var hostMacOSGuests: Int?
    /// Seats Tartelet's own macOS runner pool takes while it is started.
    public var ownPoolSeats: Int
    public var failures: [String: SlotFailure]

    public init(
        seats: Int = SlotPlanner.macOSSeats, roles: [SlotRoleObservation], pool: ExternalPoolReading,
        hostMacOSGuests: Int?, ownPoolSeats: Int = 0, failures: [String: SlotFailure] = [:]
    ) {
        self.seats = seats
        self.roles = roles
        self.pool = pool
        self.hostMacOSGuests = hostMacOSGuests
        self.ownPoolSeats = ownPoolSeats
        self.failures = failures
    }
}

public struct SlotStep: Equatable, Sendable {
    public enum Action: String, Sendable {
        case stop
        case start
        case waitPool
    }

    public var action: Action
    public var vm: String?
    /// The app may take the step now; otherwise `detail` says what it waits for.
    public var ready: Bool
    public var detail: String?

    public init(action: Action, vm: String? = nil, ready: Bool, detail: String? = nil) {
        self.action = action
        self.vm = vm
        self.ready = ready
        self.detail = detail
    }
}

/// Something that keeps a plan from settling until someone acts on it.
public struct SlotBlock: Equatable, Sendable {
    public enum Code: String, CaseIterable, Sendable {
        case stopRefused
        case startFailed
        case capacity
        case poolNotReporting
        case poolReportUnreadable
        case hostUnreadable
        case seatOutsidePlan
        case ownPoolHoldsSeats
        case vmUnavailable
        case unknownRole
        case restartLimit
    }

    public var code: Code
    public var vm: String?
    public var message: String

    public init(code: Code, vm: String? = nil, message: String) {
        self.code = code
        self.vm = vm
        self.message = message
    }
}

public struct SlotAssessment: Equatable, Sendable {
    public enum State: String, Sendable {
        case settled
        case pending
        case blocked
    }

    public var state: State
    public var steps: [SlotStep]
    public var blocked: [SlotBlock]
    public var notes: [String]
    /// The pool's running and starting guests, from a fresh report; nil when it is missing, unreadable or stale.
    public var poolGuests: Int?
    /// macOS guests that are neither the pool's, a role's nor Tartelet's own runners'; nil when that cannot be told.
    public var outsidePlan: Int?
}

/// Judges a plan against what runs: the ordered steps left, and what blocks them. Pure, so every case is a unit test.
public enum SlotPlanner {
    /// Apple lets a Mac run two macOS guests at once.
    public static let macOSSeats = 2
    /// A report older than this is from a pool that stopped reporting; the host's own count is used instead.
    public static let reportStaleAfter: TimeInterval = 120

    public static func assess(
        _ plan: SlotPlan, _ inventory: SlotInventory, now: Date, staleAfter: TimeInterval = reportStaleAfter
    ) -> SlotAssessment {
        var steps: [SlotStep] = []
        var blocked: [SlotBlock] = []
        var notes: [String] = []
        let wanted = Set(plan.vms)
        let holding = inventory.roles.filter(\.state.holdsSeat)

        if plan.split.seats + inventory.ownPoolSeats > inventory.seats {
            blocked.append(SlotBlock(
                code: .ownPoolHoldsSeats,
                message: "Tartelet's own macOS runner pool holds \(inventory.ownPoolSeats) seat(s), so this plan no longer fits "
                    + "\(inventory.seats). Stop that pool or write a smaller plan."
            ))
        }
        for role in holding where !wanted.contains(role.name) {
            steps.append(stopStep(role, inventory, now: now, blocked: &blocked))
        }
        let pool = poolSide(plan, inventory, now: now, staleAfter: staleAfter, steps: &steps, blocked: &blocked, notes: &notes)
        let outside = outsidePlan(inventory, poolGuests: pool.guests, holdingRoles: holding.count)
        var free = pool.holds.map { inventory.seats - $0 - holding.count - inventory.ownPoolSeats - (outside ?? 0) }
        for name in plan.vms {
            guard let role = inventory.roles.first(where: { $0.name == name }) else {
                blocked.append(SlotBlock(code: .unknownRole, vm: name, message: "\(name) is in the plan but is no longer a role."))
                continue
            }
            if let step = startStep(role, inventory, outside: outside, free: &free, now: now, blocked: &blocked) {
                steps.append(step)
            }
        }
        let state: SlotAssessment.State = !blocked.isEmpty ? .blocked : steps.isEmpty ? .settled : .pending
        return SlotAssessment(
            state: state, steps: steps, blocked: unique(blocked), notes: notes, poolGuests: pool.guests, outsidePlan: outside
        )
    }

    /// macOS guests that hold a seat no plan gave them, counted from a fresh report and the host; nil when either is unknown.
    public static func outsidePlan(_ inventory: SlotInventory, now: Date, staleAfter: TimeInterval = reportStaleAfter) -> Int? {
        guard case let .report(report) = inventory.pool, now.timeIntervalSince(report.updatedAt) <= staleAfter else {
            return nil
        }
        return outsidePlan(inventory, poolGuests: report.holding, holdingRoles: inventory.roles.filter(\.state.holdsSeat).count)
    }
}

private extension SlotPlanner {
    struct PoolSide {
        /// Seats the pool may fill under this plan; nil until it is known to obey it.
        var holds: Int?
        var guests: Int?
    }

    static func stopStep(_ role: SlotRoleObservation, _ inventory: SlotInventory, now: Date, blocked: inout [SlotBlock]) -> SlotStep {
        if case let .unavailable(reason) = role.state {
            blocked.append(SlotBlock(code: .vmUnavailable, vm: role.name, message: "\(role.name) may hold a seat but its state cannot be read: \(reason)"))
            return SlotStep(action: .stop, vm: role.name, ready: false, detail: "Its state cannot be read.")
        }
        guard role.state == .running else {
            return SlotStep(action: .stop, vm: role.name, ready: false, detail: role.state == .stopping ? "It is shutting down." : "It is starting.")
        }
        guard let failure = inventory.failures[role.name], failure.action == .stop else {
            return SlotStep(action: .stop, vm: role.name, ready: true)
        }
        blocked.append(SlotBlock(code: failure.code, vm: role.name, message: failure.message))
        let ready = now >= failure.retryAt
        return SlotStep(action: .stop, vm: role.name, ready: ready, detail: ready ? nil : "Retried at \(failure.retryAt.formatted(.iso8601)).")
    }

    // swiftlint:disable:next function_parameter_count
    static func poolSide(
        _ plan: SlotPlan, _ inventory: SlotInventory, now: Date, staleAfter: TimeInterval,
        steps: inout [SlotStep], blocked: inout [SlotBlock], notes: inout [String]
    ) -> PoolSide {
        let cap = plan.externalPool.macOS
        switch inventory.pool {
        case .missing:
            blocked.append(SlotBlock(
                code: .poolNotReporting,
                message: "No external pool has reported (Slots/external-pool.json is missing), so nothing is started until "
                    + "one confirms generation \(plan.generation)."
            ))
            return PoolSide()
        case let .unreadable(reason):
            blocked.append(SlotBlock(code: .poolReportUnreadable, message: "The external pool's report cannot be used (\(reason)), so nothing is started."))
            return PoolSide()
        case let .report(report):
            notes += report.notes ?? []
            let age = now.timeIntervalSince(report.updatedAt)
            guard age <= staleAfter else {
                // A pool that went quiet before applying this plan may still start a guest under the old cap.
                guard report.appliedGeneration >= plan.generation else {
                    blocked.append(SlotBlock(
                        code: .poolNotReporting,
                        message: "The external pool's report is \(Int(age)) s old and never applied generation \(plan.generation), "
                            + "so nothing is started until it reports again."
                    ))
                    return PoolSide()
                }
                notes.append("The external pool's report is \(Int(age)) s old, so every macOS guest on the host is counted instead.")
                return staleSide(cap: cap, inventory, steps: &steps)
            }
            guard report.appliedGeneration >= plan.generation else {
                steps.append(SlotStep(
                    action: .waitPool, ready: false,
                    detail: "The external pool has not applied generation \(plan.generation) yet; it reports \(report.appliedGeneration)."
                ))
                return PoolSide(guests: report.holding)
            }
            if report.holding > cap {
                steps.append(SlotStep(
                    action: .waitPool, ready: false,
                    detail: "\(report.holding - cap) pool guest(s) above the plan are finishing their jobs; nothing is stopped."
                ))
            }
            return PoolSide(holds: max(cap, report.holding), guests: report.holding)
        }
    }

    /// With no fresh report, every macOS guest that is neither a role nor Tartelet's own runner counts as the pool's.
    static func staleSide(cap: Int, _ inventory: SlotInventory, steps: inout [SlotStep]) -> PoolSide {
        guard let host = inventory.hostMacOSGuests else {
            return PoolSide()
        }
        let others = max(0, host - inventory.roles.filter(\.state.holdsSeat).count - inventory.ownPoolSeats)
        if others > cap {
            steps.append(SlotStep(
                action: .waitPool, ready: false,
                detail: "\(others) macOS guest(s) besides the roles run and the plan gives the pool \(cap); waiting for them to finish."
            ))
        }
        return PoolSide(holds: max(cap, others))
    }

    // swiftlint:disable:next function_parameter_count
    static func startStep(
        _ role: SlotRoleObservation, _ inventory: SlotInventory, outside: Int?, free: inout Int?, now: Date, blocked: inout [SlotBlock]
    ) -> SlotStep? {
        let name = role.name
        switch role.state {
        case .running:
            return nil
        case .starting:
            return SlotStep(action: .start, vm: name, ready: false, detail: "It is starting.")
        case .stopping:
            return SlotStep(action: .start, vm: name, ready: false, detail: "It is still shutting down.")
        case let .unavailable(reason):
            blocked.append(SlotBlock(code: .vmUnavailable, vm: name, message: "\(name) cannot be started: \(reason)"))
            return SlotStep(action: .start, vm: name, ready: false, detail: "Its state cannot be read.")
        case .stopped:
            break
        }
        if let failure = inventory.failures[name], failure.action == .start {
            blocked.append(SlotBlock(code: failure.code, vm: name, message: failure.message))
            if now < failure.retryAt {
                return SlotStep(action: .start, vm: name, ready: false, detail: "Retried at \(failure.retryAt.formatted(.iso8601)).")
            }
        }
        guard inventory.hostMacOSGuests != nil else {
            blocked.append(SlotBlock(code: .hostUnreadable, message: "The host's macOS guests cannot be counted, so nothing is started."))
            return SlotStep(action: .start, vm: name, ready: false, detail: "The host's guests cannot be counted.")
        }
        guard let seats = free else {
            return SlotStep(action: .start, vm: name, ready: false, detail: "It waits until the external pool confirms the plan.")
        }
        guard seats < 1 else {
            free = seats - 1
            return SlotStep(action: .start, vm: name, ready: true)
        }
        if let outside, outside > 0 {
            blocked.append(SlotBlock(
                code: .seatOutsidePlan, vm: name,
                message: "\(outside) macOS guest(s) that are not the pool's, a role or Tartelet's own hold the seat \(name) needs. Stop them first."
            ))
        }
        return SlotStep(action: .start, vm: name, ready: false, detail: "It waits for a free seat.")
    }

    static func outsidePlan(_ inventory: SlotInventory, poolGuests: Int?, holdingRoles: Int) -> Int? {
        guard let host = inventory.hostMacOSGuests, let poolGuests else {
            return nil
        }
        return max(0, host - poolGuests - holdingRoles - inventory.ownPoolSeats)
    }

    static func unique(_ blocks: [SlotBlock]) -> [SlotBlock] {
        blocks.reduce(into: []) { result, block in
            if !result.contains(block) {
                result.append(block)
            }
        }
    }
}
