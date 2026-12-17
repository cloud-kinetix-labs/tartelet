import Foundation
import LoggingDomain

/// One reservation of a slot. A later admission of the same slot gets a new claim, so a late
/// release from an earlier start cannot free its successor's reservation.
public struct AdmissionClaim: Hashable, Sendable {
    public let slot: String
    private let id: UUID

    public init(slot: String) {
        self.slot = slot
        self.id = UUID()
    }
}

public enum HostCapacityReadError: LocalizedError, Equatable {
    case noReadableTemplate

    public var errorDescription: String? {
        "Select a template that Tart can read to estimate capacity"
    }
}

public protocol VirtualMachineStartAdmission: AnyObject, Sendable {
    /// Returns once the slot holds a reservation for a clone of the template, waiting while the host cannot take another guest.
    func admit(
        slot: String,
        template: String,
        onHold: @escaping @Sendable ([CapacityHoldReason]) -> Void
    ) async throws -> AdmissionClaim
    /// Call only after the claim's guest is confirmed deleted, or was never created.
    func release(_ claim: AdmissionClaim) async
}

public actor HostCapacityAdmission: VirtualMachineStartAdmission, ManualMachineAdmission {
    private let snapshotProvider: HostSnapshotProvider
    nonisolated public let policy: CapacityPolicy
    private let logger: Logger
    private let sleep: @Sendable (Duration) async throws -> Void
    private let recheckInterval: Duration
    private let observeSnapshot: @Sendable (HostSnapshot) -> Void
    private var reservations: [String: (claim: AdmissionClaim, guest: ManagedGuest)] = [:]

    var reservedSlots: [String] {
        reservations.keys.sorted()
    }

    public init(
        snapshotProvider: HostSnapshotProvider,
        policy: CapacityPolicy = CapacityPolicy(),
        logger: Logger,
        recheckInterval: Duration = .seconds(30),
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        observeSnapshot: @escaping @Sendable (HostSnapshot) -> Void = { _ in }
    ) {
        self.observeSnapshot = observeSnapshot
        self.snapshotProvider = snapshotProvider
        self.policy = policy
        self.logger = logger
        self.recheckInterval = recheckInterval
        self.sleep = sleep
    }

    /// One admission serves every pool on the host, so all pools' running and starting guests share one budget.
    public func admit(
        slot: String,
        template: String,
        onHold: @escaping @Sendable ([CapacityHoldReason]) -> Void
    ) async throws -> AdmissionClaim {
        var lastReasons: [CapacityHoldReason]?
        var passesSinceHold = 0
        while true {
            try Task.checkCancellation()
            let decision: CapacityDecision
            let spec: GuestSpec?
            do {
                let snapshot = try await snapshotProvider.snapshot(template: template)
                observeSnapshot(snapshot)
                // No suspension between evaluating and reserving, so concurrent starts see each other's reservations.
                let committed = reservations.filter { $0.key != slot }.map(\.value.guest)
                decision = policy.evaluate(snapshot, committed: committed, proposed: [snapshot.template])
                spec = snapshot.template
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                decision = .hold([.snapshotUnavailable(error.localizedDescription)])
                spec = nil
            }
            switch decision {
            case .admit:
                passesSinceHold += 1
                // After a hold, require two consecutive passing snapshots so a brief recovery does not admit.
                if let spec, lastReasons == nil || passesSinceHold >= 2 {
                    let claim = AdmissionClaim(slot: slot)
                    reservations[slot] = (claim, ManagedGuest(name: slot, spec: spec))
                    if lastReasons != nil {
                        logger.info("Capacity recovered, starting \(slot)")
                    }
                    return claim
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

    /// One fresh check for a manual start: reserves at once when the guest fits, otherwise refuses with the reasons.
    /// Runner starts and this check share the reservations, so neither can spend the other's slot.
    public func admitNow(slot: String, template: String) async throws -> AdmissionClaim {
        let snapshot: HostSnapshot
        do {
            snapshot = try await snapshotProvider.snapshot(template: template)
        } catch {
            throw CapacityRefusal(reasons: [.snapshotUnavailable(error.localizedDescription)])
        }
        let committed = reservations.filter { $0.key != slot }.map(\.value.guest)
        if case let .hold(reasons) = policy.evaluate(snapshot, committed: committed, proposed: [snapshot.template]) {
            throw CapacityRefusal(reasons: reasons)
        }
        let claim = AdmissionClaim(slot: slot)
        reservations[slot] = (claim, ManagedGuest(name: slot, spec: snapshot.template))
        logger.info("Admitted manual start of \(slot)")
        return claim
    }

    /// Reads the host and the reservations for an estimate. Nothing is reserved, started or changed.
    public func read(templates names: [RunnerPool: String]) async throws -> HostCapacityReading {
        var templates: [RunnerPool: GuestSpec] = [:]
        for pool in RunnerPool.allCases {
            if let name = names[pool], let spec = try? await snapshotProvider.guestSpec(template: name) {
                templates[pool] = spec
            }
        }
        guard let readable = RunnerPool.allCases.first(where: { templates[$0] != nil }), let name = names[readable] else {
            throw HostCapacityReadError.noReadableTemplate
        }
        let snapshot = try await snapshotProvider.snapshot(template: name)
        return HostCapacityReading(policy: policy, snapshot: snapshot, templates: templates, committed: reservations.values.map(\.guest).sorted { $0.name < $1.name })
    }

    public func release(_ claim: AdmissionClaim) {
        if reservations[claim.slot]?.claim == claim {
            reservations[claim.slot] = nil
        }
    }
}
