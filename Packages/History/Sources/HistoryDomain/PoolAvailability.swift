import Foundation
import VirtualMachineDomain

/// How one pool spent the observed period, from its lifecycle events clipped to that period.
/// A guest counts as available from its start until it exits; GitHub's assignment of a job is the
/// only proof its runner registered.
public struct PoolAvailability: Equatable, Sendable {
    public private(set) var onlineSeconds: TimeInterval = 0
    public private(set) var offlineSeconds: TimeInterval = 0
    public private(set) var guestSeconds: TimeInterval = 0
    public private(set) var provisioningSeconds: TimeInterval = 0
    public private(set) var cleanupSeconds: TimeInterval = 0
    public private(set) var heldSeconds: TimeInterval = 0
    /// Starts of a pool that was never seen stopping, as when the app quit or crashed with it running.
    public private(set) var discontinuities = 0
    public private(set) var guestStarts = 0
    /// Guests whose runner acknowledged its launch.
    public private(set) var runnerLaunches = 0
    /// Guests that exited without acknowledging a runner launch.
    public private(set) var unconfirmedLaunches = 0
    public private(set) var cloneFailures = 0
    public private(set) var deleteFailures = 0
    /// Admission to running guest: clone and boot.
    public private(set) var medianProvisioning: TimeInterval?
    /// Running guest to acknowledged runner launch: SSH, setup and runner install.
    public private(set) var medianReadiness: TimeInterval?
    /// Exit to confirmed deletion, before the slot can be admitted again.
    public private(set) var medianRecycle: TimeInterval?

    private struct SlotState {
        var heldAt: Date?
        var admittedAt: Date?
        var startedAt: Date?
        var exitedAt: Date?
        var launched = false
    }

    init(_ records: [LifecycleRecord], span: DateInterval) {
        var onlineSince: Date?
        var lastDate: Date?
        var provisioning: [TimeInterval] = []
        var readiness: [TimeInterval] = []
        var recycle: [TimeInterval] = []
        func within(_ date: Date) -> Bool {
            span.contains(date)
        }
        var slots: [String: SlotState] = [:]
        func add(_ keyPath: WritableKeyPath<Self, TimeInterval>, from start: Date?, to end: Date) {
            guard let start else {
                return
            }
            let clipped = min(end, span.end).timeIntervalSince(max(start, span.start))
            self[keyPath: keyPath] += max(0, clipped)
        }
        func closeAll(at date: Date) {
            add(\.onlineSeconds, from: onlineSince, to: date)
            for state in slots.values {
                add(\.guestSeconds, from: state.startedAt, to: date)
            }
            onlineSince = nil
            slots = [:]
        }
        for record in records.sorted(by: { $0.date < $1.date }) where record.date <= span.end {
            let date = record.date
            let slot = record.event.slot ?? ""
            switch record.event.kind {
            case .fleetStarted:
                if onlineSince != nil {
                    discontinuities += 1
                    closeAll(at: lastDate ?? date)
                }
                onlineSince = date
            case .fleetStopped:
                closeAll(at: date)
            case .held:
                slots[slot, default: SlotState()].heldAt = slots[slot]?.heldAt ?? date
            case .admitted:
                add(\.heldSeconds, from: slots[slot]?.heldAt, to: date)
                slots[slot, default: SlotState()].heldAt = nil
                slots[slot]?.admittedAt = date
            case .cloneFailed:
                slots[slot]?.admittedAt = nil
                if within(date) {
                    cloneFailures += 1
                }
            case .started:
                add(\.provisioningSeconds, from: slots[slot]?.admittedAt, to: date)
                if within(date) {
                    guestStarts += 1
                    if let admittedAt = slots[slot]?.admittedAt {
                        provisioning.append(date.timeIntervalSince(admittedAt))
                    }
                }
                slots[slot, default: SlotState()].admittedAt = nil
                slots[slot]?.startedAt = date
                slots[slot]?.launched = false
            case .runnerLaunched:
                if let startedAt = slots[slot]?.startedAt, slots[slot]?.launched == false {
                    slots[slot]?.launched = true
                    if within(date) {
                        runnerLaunches += 1
                        readiness.append(date.timeIntervalSince(startedAt))
                    }
                }
            case .exited:
                add(\.guestSeconds, from: slots[slot]?.startedAt, to: date)
                if within(date), slots[slot]?.startedAt != nil, slots[slot]?.launched == false {
                    unconfirmedLaunches += 1
                }
                slots[slot, default: SlotState()].startedAt = nil
                slots[slot]?.launched = false
                slots[slot]?.exitedAt = date
            case .deleted, .deleteFailed:
                add(\.cleanupSeconds, from: slots[slot]?.exitedAt, to: date)
                if within(date) {
                    if let exitedAt = slots[slot]?.exitedAt {
                        recycle.append(date.timeIntervalSince(exitedAt))
                    }
                    if record.event.kind == .deleteFailed {
                        deleteFailures += 1
                    }
                }
                slots[slot]?.exitedAt = nil
            }
            lastDate = date
        }
        if onlineSince != nil {
            closeAll(at: span.end)
        }
        offlineSeconds = max(0, span.duration - onlineSeconds)
        medianProvisioning = PoolHistory.nearestRank(0.5, of: provisioning.sorted())
        medianReadiness = PoolHistory.nearestRank(0.5, of: readiness.sorted())
        medianRecycle = PoolHistory.nearestRank(0.5, of: recycle.sorted())
    }
}
