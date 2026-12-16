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
    private var activeTasks: [String: Task<(), Never>] = [:]
    private var admittingSlots: Set<String> = []

    public init(logger: Logger, admission: VirtualMachineStartAdmission, baseVirtualMachine: VirtualMachine) {
        self.logger = logger
        self.baseVirtualMachine = baseVirtualMachine
        self.admission = admission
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
    private func startSequentiallyRunningVirtualMachines(named name: String) {
        // Replacement loops run on the main actor, where start and stop are called, so they never mutate fleet state concurrently.
        let task = Task { @MainActor in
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
                    if isStopping {
                        activeTasks[name]?.cancel()
                    }
                } catch {
                    // Ignore the error and try again until the task is cancelled. The error should
                    // have been logged so we know what is going on in case we need to debug.
                    // However, the actual error is not important at this point so we ignore it and
                    // let the loop run again, thus giving us another chance to start the virtual machine.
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
                do {
                    try await virtualMachine.delete()
                    logger.info("Did delete virtual machine named \(virtualMachine.name)")
                    await admission.release(slot: virtualMachine.name)
                } catch {
                    logger.info("Could not delete virtual machine named \(virtualMachine.name)")
                    throw error
                }
            } catch {
                logger.info(
                    "Virtual machine named \(virtualMachine.name) stopped with message: "
                    + error.localizedDescription
                )
                throw error
            }
        } onCancel: {
            Task.detached(priority: .high) {
                self.logger.info("Stop virtual machine named \(virtualMachine.name)")
                do {
                    try await virtualMachine.delete()
                    await self.admission.release(slot: virtualMachine.name)
                } catch {
                    self.logger.info(
                        "Could not delete virtual machine named \(virtualMachine.name): "
                        + error.localizedDescription
                    )
                    throw error
                }
            }
        }
    }
}
