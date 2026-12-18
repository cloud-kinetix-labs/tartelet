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

    fileprivate struct SlotState {
        var heldAt: Date?
        var admittedAt: Date?
        var startedAt: Date?
        var exitedAt: Date?
        var launched = false
    }

    /// The pool's state while its records are replayed in date order.
    fileprivate struct Progress {
        let span: DateInterval
        var onlineSince: Date?
        var lastDate: Date?
        var slots: [String: SlotState] = [:]
        var provisioning: [TimeInterval] = []
        var readiness: [TimeInterval] = []
        var recycle: [TimeInterval] = []

        func within(_ date: Date) -> Bool {
            span.contains(date)
        }
    }

    init(_ records: [LifecycleRecord], span: DateInterval) {
        var progress = Progress(span: span)
        for record in records.sorted(by: { $0.date < $1.date }) where record.date <= span.end {
            apply(record, to: &progress)
            progress.lastDate = record.date
        }
        if progress.onlineSince != nil {
            closeAll(at: span.end, &progress)
        }
        offlineSeconds = max(0, span.duration - onlineSeconds)
        medianProvisioning = PoolHistory.nearestRank(0.5, of: progress.provisioning.sorted())
        medianReadiness = PoolHistory.nearestRank(0.5, of: progress.readiness.sorted())
        medianRecycle = PoolHistory.nearestRank(0.5, of: progress.recycle.sorted())
    }
}

private extension PoolAvailability {
    mutating func apply(_ record: LifecycleRecord, to progress: inout Progress) {
        let date = record.date
        let slot = record.event.slot ?? ""
        switch record.event.kind {
        case .fleetStarted:
            fleetStarted(at: date, &progress)
        case .fleetStopped:
            closeAll(at: date, &progress)
        case .held:
            progress.slots[slot, default: SlotState()].heldAt = progress.slots[slot]?.heldAt ?? date
        case .admitted:
            add(\.heldSeconds, from: progress.slots[slot]?.heldAt, to: date, in: progress.span)
            progress.slots[slot, default: SlotState()].heldAt = nil
            progress.slots[slot]?.admittedAt = date
        case .cloneFailed:
            progress.slots[slot]?.admittedAt = nil
            if progress.within(date) {
                cloneFailures += 1
            }
        case .started:
            started(slot, at: date, &progress)
        case .runnerLaunched:
            runnerLaunched(slot, at: date, &progress)
        case .exited:
            exited(slot, at: date, &progress)
        case .deleted, .deleteFailed:
            deleted(slot, at: date, failed: record.event.kind == .deleteFailed, &progress)
        }
    }

    /// A start without a stop since the last one: the pool was offline from its last record until now.
    mutating func fleetStarted(at date: Date, _ progress: inout Progress) {
        if progress.onlineSince != nil {
            discontinuities += 1
            closeAll(at: progress.lastDate ?? date, &progress)
        }
        progress.onlineSince = date
    }

    mutating func started(_ slot: String, at date: Date, _ progress: inout Progress) {
        add(\.provisioningSeconds, from: progress.slots[slot]?.admittedAt, to: date, in: progress.span)
        if progress.within(date) {
            guestStarts += 1
            if let admittedAt = progress.slots[slot]?.admittedAt {
                progress.provisioning.append(date.timeIntervalSince(admittedAt))
            }
        }
        progress.slots[slot, default: SlotState()].admittedAt = nil
        progress.slots[slot]?.startedAt = date
        progress.slots[slot]?.launched = false
    }

    mutating func runnerLaunched(_ slot: String, at date: Date, _ progress: inout Progress) {
        guard let startedAt = progress.slots[slot]?.startedAt, progress.slots[slot]?.launched == false else {
            return
        }
        progress.slots[slot]?.launched = true
        if progress.within(date) {
            runnerLaunches += 1
            progress.readiness.append(date.timeIntervalSince(startedAt))
        }
    }

    mutating func exited(_ slot: String, at date: Date, _ progress: inout Progress) {
        add(\.guestSeconds, from: progress.slots[slot]?.startedAt, to: date, in: progress.span)
        if progress.within(date), progress.slots[slot]?.startedAt != nil, progress.slots[slot]?.launched == false {
            unconfirmedLaunches += 1
        }
        progress.slots[slot, default: SlotState()].startedAt = nil
        progress.slots[slot]?.launched = false
        progress.slots[slot]?.exitedAt = date
    }

    mutating func deleted(_ slot: String, at date: Date, failed: Bool, _ progress: inout Progress) {
        add(\.cleanupSeconds, from: progress.slots[slot]?.exitedAt, to: date, in: progress.span)
        if progress.within(date) {
            if let exitedAt = progress.slots[slot]?.exitedAt {
                progress.recycle.append(date.timeIntervalSince(exitedAt))
            }
            if failed {
                deleteFailures += 1
            }
        }
        progress.slots[slot]?.exitedAt = nil
    }

    mutating func closeAll(at date: Date, _ progress: inout Progress) {
        add(\.onlineSeconds, from: progress.onlineSince, to: date, in: progress.span)
        for state in progress.slots.values {
            add(\.guestSeconds, from: state.startedAt, to: date, in: progress.span)
        }
        progress.onlineSince = nil
        progress.slots = [:]
    }

    mutating func add(_ keyPath: WritableKeyPath<Self, TimeInterval>, from start: Date?, to end: Date, in span: DateInterval) {
        guard let start else {
            return
        }
        let clipped = min(end, span.end).timeIntervalSince(max(start, span.start))
        self[keyPath: keyPath] += max(0, clipped)
    }
}
