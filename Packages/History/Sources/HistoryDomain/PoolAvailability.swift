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

    private struct SlotState {
        var heldAt: Date?
        var admittedAt: Date?
        var startedAt: Date?
        var exitedAt: Date?
    }

    init(_ records: [LifecycleRecord], span: DateInterval) {
        var onlineSince: Date?
        var lastDate: Date?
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
            case .started:
                add(\.provisioningSeconds, from: slots[slot]?.admittedAt, to: date)
                slots[slot, default: SlotState()].admittedAt = nil
                slots[slot]?.startedAt = date
            case .exited:
                add(\.guestSeconds, from: slots[slot]?.startedAt, to: date)
                slots[slot, default: SlotState()].startedAt = nil
                slots[slot]?.exitedAt = date
            case .deleted, .deleteFailed:
                add(\.cleanupSeconds, from: slots[slot]?.exitedAt, to: date)
                slots[slot]?.exitedAt = nil
            }
            lastDate = date
        }
        if onlineSince != nil {
            closeAll(at: span.end)
        }
        offlineSeconds = max(0, span.duration - onlineSeconds)
    }
}
