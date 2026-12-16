import Foundation
import LoggingDomain

public protocol VirtualMachineStartAdmission: AnyObject, Sendable {
    /// Returns once the slot holds a reservation, waiting while the host cannot take another guest.
    func admit(slot: String, onHold: @escaping @Sendable ([CapacityHoldReason]) -> Void) async throws
    /// Call only after the slot's guest is confirmed deleted, or was never created.
    func release(slot: String) async
}

public extension VirtualMachineStartAdmission {
    func admit(slot: String) async throws {
        try await admit(slot: slot) { _ in }
    }
}

public actor HostCapacityAdmission: VirtualMachineStartAdmission {
    private let snapshotProvider: HostSnapshotProvider
    private let policy: CapacityPolicy
    private let logger: Logger
    private let sleep: @Sendable (Duration) async throws -> Void
    private let recheckInterval: Duration
    private var reservations: [String: ManagedGuest] = [:]

    var reservedSlots: [String] {
        reservations.keys.sorted()
    }

    public init(
        snapshotProvider: HostSnapshotProvider,
        policy: CapacityPolicy = CapacityPolicy(),
        logger: Logger,
        recheckInterval: Duration = .seconds(30),
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.snapshotProvider = snapshotProvider
        self.policy = policy
        self.logger = logger
        self.recheckInterval = recheckInterval
        self.sleep = sleep
    }

    public func admit(slot: String, onHold: @escaping @Sendable ([CapacityHoldReason]) -> Void) async throws {
        var lastReasons: [CapacityHoldReason]?
        var passesSinceHold = 0
        while true {
            try Task.checkCancellation()
            let decision: CapacityDecision
            let template: GuestSpec?
            do {
                let snapshot = try await snapshotProvider.snapshot()
                // No suspension between evaluating and reserving, so concurrent starts see each other's reservations.
                let committed = reservations.filter { $0.key != slot }.map(\.value)
                decision = policy.evaluate(snapshot, committed: committed, proposed: [snapshot.template])
                template = snapshot.template
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                decision = .hold([.snapshotUnavailable(error.localizedDescription)])
                template = nil
            }
            switch decision {
            case .admit:
                passesSinceHold += 1
                // After a hold, require two consecutive passing snapshots so a brief recovery does not admit.
                if let template, lastReasons == nil || passesSinceHold >= 2 {
                    reservations[slot] = ManagedGuest(name: slot, spec: template)
                    if lastReasons != nil {
                        logger.info("Capacity recovered, starting \(slot)")
                    }
                    return
                }
            case let .hold(reasons):
                passesSinceHold = 0
                if reasons != lastReasons {
                    logger.info("Holding start of \(slot): " + reasons.map(\.description).joined(separator: "; "))
                    onHold(reasons)
                    lastReasons = reasons
                }
            }
            try await sleep(recheckInterval)
        }
    }

    public func release(slot: String) {
        reservations[slot] = nil
    }
}
