import LoggingDomain
import Observation

@Observable
public final class VirtualMachineFleet {
    public private(set) var isStarted = false
    public private(set) var isStopping = false
    /// Starts waiting for host capacity, keyed by virtual machine name, with the reasons they are held.
    public private(set) var heldStarts: [String: [CapacityHoldReason]] = [:]

    private let logger: Logger
    private let baseVirtualMachine: VirtualMachine
    private let admission: VirtualMachineStartAdmission
    private let sleep: (Duration) async throws -> Void
    private var activeTasks: [String: Task<(), Never>] = [:]
    private var admittingSlots: Set<String> = []

    public init(
        logger: Logger,
        admission: VirtualMachineStartAdmission,
        baseVirtualMachine: VirtualMachine,
        sleep: @escaping (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.logger = logger
        self.baseVirtualMachine = baseVirtualMachine
        self.admission = admission
        self.sleep = sleep
    }

    public func start(numberOfMachines: Int) {
        guard !isStarted else {
            return
        }
        guard baseVirtualMachine.canStart else {
            return
        }
        isStarted = true
        for index in 0 ..< numberOfMachines {
            let name = baseVirtualMachine.name + "-\(index + 1)"
            startSequentiallyRunningVirtualMachines(named: name)
        }
    }

    public func stopImmediately() {
        isStarted = false
        isStopping = false
        heldStarts = [:]
        for (_, task) in activeTasks {
            task.cancel()
        }
        activeTasks = [:]
    }

    public func stop() {
        isStopping = true
        // Starts still waiting for capacity have no job to finish, so stop them now.
        for name in admittingSlots {
            activeTasks[name]?.cancel()
        }
    }
}

private extension VirtualMachineFleet {
    private static let initialRetryDelay: Duration = .seconds(5)
    private static let maximumRetryDelay: Duration = .seconds(300)

    private static func retryDelay(afterConsecutiveFailures failures: Int) -> Duration {
        var delay = initialRetryDelay
        for _ in 1 ..< failures where delay < maximumRetryDelay {
            delay *= 2
        }
        return min(delay, maximumRetryDelay)
    }

    private func startSequentiallyRunningVirtualMachines(named name: String) {
        // Replacement loops run on the main actor, where start and stop are called, so they never mutate fleet state concurrently.
        let task = Task { @MainActor in
            var consecutiveFailures = 0
            while !Task.isCancelled {
                do {
                    try await admit(name)
                    let virtualMachine: VirtualMachine
                    do {
                        virtualMachine = try await baseVirtualMachine.clone(named: name)
                    } catch {
                        await admission.release(slot: name)
                        throw error
                    }
                    try await runVirtualMachine(virtualMachine)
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
            logger.info("Task running virtual machine named \(name) was cancelled.")
            heldStarts.removeValue(forKey: name)
            activeTasks.removeValue(forKey: name)
            if activeTasks.isEmpty {
                stopImmediately()
            }
        }
        activeTasks[name] = task
    }

    @MainActor
    private func admit(_ name: String) async throws {
        admittingSlots.insert(name)
        defer {
            admittingSlots.remove(name)
            heldStarts.removeValue(forKey: name)
        }
        guard !isStopping else {
            throw CancellationError()
        }
        try await admission.admit(slot: name) { [weak self] reasons in
            Task { @MainActor in
                if self?.admittingSlots.contains(name) == true {
                    self?.heldStarts[name] = reasons
                }
            }
        }
    }

    @MainActor
    private func runVirtualMachine(_ virtualMachine: VirtualMachine) async throws {
        try await withTaskCancellationHandler {
            logger.info("Start virtual machine named \(virtualMachine.name)")
            do {
                try await virtualMachine.start()
                logger.info("Did stop virtual machine named \(virtualMachine.name)")
            } catch {
                logger.info(
                    "Virtual machine named \(virtualMachine.name) stopped with message: "
                    + error.localizedDescription
                )
                // On cancellation the handler below deletes the clone.
                if !Task.isCancelled {
                    try? await deleteAndRelease(virtualMachine)
                }
                throw error
            }
            try await deleteAndRelease(virtualMachine)
        } onCancel: {
            Task.detached(priority: .high) {
                self.logger.info("Stop virtual machine named \(virtualMachine.name)")
                try? await self.deleteAndRelease(virtualMachine)
            }
        }
    }

    /// Releases the slot's reservation only once its clone is confirmed deleted.
    private func deleteAndRelease(_ virtualMachine: VirtualMachine) async throws {
        do {
            try await virtualMachine.delete()
            logger.info("Did delete virtual machine named \(virtualMachine.name)")
            await admission.release(slot: virtualMachine.name)
        } catch {
            logger.info(
                "Could not delete virtual machine named \(virtualMachine.name): "
                + error.localizedDescription
            )
            throw error
        }
    }
}
