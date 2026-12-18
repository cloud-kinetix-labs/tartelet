import Foundation
import LoggingDomain
import Observation

@Observable
public final class VirtualMachineFleet {
    public private(set) var isStarted = false
    public private(set) var isStopping = false
    /// Starts waiting for host capacity, keyed by virtual machine name, with the reasons they are held.
    public private(set) var heldStarts: [String: [CapacityHoldReason]] = [:]
    public let maximumNumberOfMachines: Int
    public var hasTemplate: Bool {
        baseVirtualMachine.canStart
    }
    /// Only valid when `hasTemplate` is true.
    public var templateName: String {
        baseVirtualMachine.name
    }
    /// Names of clones this fleet may own right now, including those still being deleted after an immediate stop.
    public var slotNamesInUse: Set<String> {
        Set(slots.keys).union(retiringSlots.keys)
    }

    private let logger: Logger
    private let baseVirtualMachine: VirtualMachine
    private let admission: VirtualMachineStartAdmission
    private let sleep: (Duration) async throws -> Void
    private let recordLifecycle: (VirtualMachineLifecycleEvent) -> Void
    @ObservationIgnored private var slots: [String: Slot] = [:]
    /// Slots cancelled by an immediate stop whose clone may still be being deleted. A new start of
    /// the same slot waits for them, so cleanup and a replacement never overlap on one name.
    @ObservationIgnored private var retiringSlots: [String: Slot] = [:]

    public init(
        logger: Logger,
        admission: VirtualMachineStartAdmission,
        baseVirtualMachine: VirtualMachine,
        maximumNumberOfMachines: Int = 2,
        sleep: @escaping (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        recordLifecycle: @escaping (VirtualMachineLifecycleEvent) -> Void = { _ in }
    ) {
        self.logger = logger
        self.baseVirtualMachine = baseVirtualMachine
        self.admission = admission
        self.maximumNumberOfMachines = maximumNumberOfMachines
        self.sleep = sleep
        self.recordLifecycle = recordLifecycle
    }

    public func slotNames(numberOfMachines: Int) -> [String] {
        (0 ..< max(numberOfMachines, 0)).map { baseVirtualMachine.name + "-\($0 + 1)" }
    }

    /// Starts one replacement loop per machine. A count of zero, or above the fleet's limit, starts nothing.
    @discardableResult
    public func start(numberOfMachines: Int) -> Bool {
        guard !isStarted, baseVirtualMachine.canStart else {
            return false
        }
        guard numberOfMachines > 0 else {
            return false
        }
        guard numberOfMachines <= maximumNumberOfMachines else {
            logger.error("Not starting \(numberOfMachines) virtual machines; the limit is \(maximumNumberOfMachines)")
            return false
        }
        isStarted = true
        record(.fleetStarted, detail: String(numberOfMachines))
        for name in slotNames(numberOfMachines: numberOfMachines) {
            startSlot(named: name)
        }
        return true
    }

    public func stopImmediately() {
        if isStarted {
            record(.fleetStopped)
        }
        isStarted = false
        isStopping = false
        heldStarts = [:]
        for (name, slot) in slots {
            slot.task?.cancel()
            retiringSlots[name] = slot
        }
        slots = [:]
    }

    /// Drains the fleet: running jobs finish without replacement, and slots without a guest stop now.
    public func stop() {
        guard isStarted else {
            return
        }
        isStopping = true
        for slot in slots.values where !slot.hasGuest {
            slot.task?.cancel()
        }
    }
}

private extension VirtualMachineFleet {
    private static let initialRetryDelay: Duration = .seconds(5)
    private static let maximumRetryDelay: Duration = .seconds(300)

    private final class Slot {
        let id = UUID()
        var task: Task<(), Never>?
        var hasGuest = false
        var isAdmitting = false
    }

    private static func retryDelay(afterConsecutiveFailures failures: Int) -> Duration {
        var delay = initialRetryDelay
        for _ in 1 ..< failures where delay < maximumRetryDelay {
            delay *= 2
        }
        return min(delay, maximumRetryDelay)
    }

    private func startSlot(named name: String) {
        let slot = Slot()
        let predecessor = retiringSlots[name]?.task
        // Replacement loops run on the main actor, where start and stop are called, so they never mutate fleet state concurrently.
        slot.task = Task { @MainActor in
            await predecessor?.value
            await runReplacementLoop(named: name, slot: slot)
            logger.info("Task running virtual machine named \(name) was cancelled.")
            if retiringSlots[name] === slot {
                retiringSlots[name] = nil
            }
            // A cancelled slot never touches state that now belongs to its successor.
            if slots[name] === slot {
                slots[name] = nil
                heldStarts[name] = nil
                if slots.isEmpty {
                    record(.fleetStopped)
                    isStarted = false
                    isStopping = false
                }
            }
        }
        slots[name] = slot
    }

    @MainActor
    private func runReplacementLoop(named name: String, slot: Slot) async {
        var consecutiveFailures = 0
        while !Task.isCancelled {
            do {
                let claim = try await admit(name, slot: slot)
                try await runGuest(named: name, slot: slot, claim: claim)
                consecutiveFailures = 0
            } catch {
                // The error has been logged. Retry after a delay that grows with each consecutive
                // failure, so a broken image or an unreachable service cannot cause a tight loop.
                consecutiveFailures += 1
            }
            if isStopping {
                break
            }
            if consecutiveFailures > 0 && !Task.isCancelled {
                let delay = Self.retryDelay(afterConsecutiveFailures: consecutiveFailures)
                logger.info("Retrying virtual machine named \(name) in \(delay).")
                try? await sleep(delay)
            }
        }
    }

    @MainActor
    private func admit(_ name: String, slot: Slot) async throws -> AdmissionClaim {
        try Task.checkCancellation()
        guard !isStopping else {
            throw CancellationError()
        }
        slot.isAdmitting = true
        defer {
            slot.isAdmitting = false
            if slots[name] === slot {
                heldStarts[name] = nil
            }
        }
        let claim = try await admission.admit(slot: name, template: baseVirtualMachine.name) { [weak self] reasons in
            Task { @MainActor in
                if let self, slot.isAdmitting, self.slots[name] === slot {
                    self.heldStarts[name] = reasons
                    self.record(.held, slot: name, detail: reasons.map(\.description).joined(separator: "; "))
                }
            }
        }
        record(.admitted, slot: name)
        return claim
    }

    /// Clones, runs and deletes one guest. The reservation is released only once the clone is
    /// confirmed deleted, or when cloning failed and nothing was created.
    @MainActor
    private func runGuest(named name: String, slot: Slot, claim: AdmissionClaim) async throws {
        let virtualMachine: VirtualMachine
        do {
            virtualMachine = try await baseVirtualMachine.clone(named: name)
        } catch {
            record(.cloneFailed, slot: name, detail: error.localizedDescription)
            await admission.release(claim)
            throw error
        }
        slot.hasGuest = true
        defer {
            slot.hasGuest = false
        }
        let cleanup = GuestCleanup(virtualMachine: virtualMachine, logger: logger)
        let outcome: Result<Void, Error> = await withTaskCancellationHandler {
            guard !Task.isCancelled else {
                return .failure(CancellationError())
            }
            logger.info("Start virtual machine named \(virtualMachine.name)")
            record(.started, slot: name)
            do {
                try await virtualMachine.start()
                logger.info("Did stop virtual machine named \(virtualMachine.name)")
                return .success(())
            } catch {
                logger.info(
                    "Virtual machine named \(virtualMachine.name) stopped with message: "
                    + error.localizedDescription
                )
                return .failure(error)
            }
        } onCancel: {
            cleanup.begin()
        }
        if case .success = outcome {
            record(.exited, slot: name)
        } else {
            record(.exited, slot: name, detail: "stopped early")
        }
        let isDeleted = await cleanup.begin().value
        record(isDeleted ? .deleted : .deleteFailed, slot: name)
        if isDeleted {
            await admission.release(claim)
        }
        try outcome.get()
        if !isDeleted {
            throw GuestCleanupError.notDeleted(name)
        }
    }
}

private extension VirtualMachineFleet {
    func record(_ kind: VirtualMachineLifecycleEvent.Kind, slot: String? = nil, detail: String? = nil) {
        recordLifecycle(VirtualMachineLifecycleEvent(kind: kind, slot: slot, template: baseVirtualMachine.name, detail: detail))
    }
}

private enum GuestCleanupError: LocalizedError {
    case notDeleted(String)

    var errorDescription: String? {
        switch self {
        case let .notDeleted(name):
            return "Could not delete virtual machine named \(name)"
        }
    }
}

/// Deletes a clone exactly once, whether the guest exited or its task was cancelled. Deleting
/// also stops a running guest, which is how an immediate stop ends `start()`.
private final class GuestCleanup: @unchecked Sendable {
    private let virtualMachine: VirtualMachine
    private let logger: Logger
    private let lock = NSLock()
    private var task: Task<Bool, Never>?

    init(virtualMachine: VirtualMachine, logger: Logger) {
        self.virtualMachine = virtualMachine
        self.logger = logger
    }

    @discardableResult
    func begin() -> Task<Bool, Never> {
        lock.withLock {
            if let task {
                return task
            }
            let virtualMachine = virtualMachine
            let logger = logger
            let task = Task.detached(priority: .high) {
                do {
                    try await virtualMachine.delete()
                    logger.info("Did delete virtual machine named \(virtualMachine.name)")
                    return true
                } catch {
                    logger.info(
                        "Could not delete virtual machine named \(virtualMachine.name): "
                        + error.localizedDescription
                    )
                    return false
                }
            }
            self.task = task
            return task
        }
    }
}
