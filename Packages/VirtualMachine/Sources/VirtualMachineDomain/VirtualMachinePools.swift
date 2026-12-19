import Foundation
import Observation

/// The macOS and Linux fleets on one host. Each pool starts, drains and fails on its own; they share
/// one capacity admission, so neither can spend the other's reservations.
@Observable
public final class VirtualMachinePools {
    /// Why the last start of a pool was refused, until that pool starts again.
    public private(set) var startRefusals: [RunnerPool: String] = [:]
    public var isAnyStarted: Bool {
        RunnerPool.allCases.contains { fleet($0).isStarted }
    }

    private let macOS: VirtualMachineFleet
    private let linux: VirtualMachineFleet
    private let customRunnerName: (RunnerPool) -> String
    private let protectedNames: () -> Set<String>

    /// `protectedNames` are manual VMs in the runner library. A pool deletes its clones by name, so it never starts
    /// with a template or clone name that one of them holds.
    public init(
        macOS: VirtualMachineFleet,
        linux: VirtualMachineFleet,
        customRunnerName: @escaping (RunnerPool) -> String,
        protectedNames: @escaping () -> Set<String> = { [] }
    ) {
        self.macOS = macOS
        self.linux = linux
        self.customRunnerName = customRunnerName
        self.protectedNames = protectedNames
    }

    public func fleet(_ pool: RunnerPool) -> VirtualMachineFleet {
        switch pool {
        case .macOS:
            macOS
        case .linux:
            linux
        }
    }

    /// Starts the pool with the saved count. Zero leaves it stopped. The count is never adjusted:
    /// starts the host cannot take are held by the admission, and a conflicting setup is refused.
    @discardableResult
    public func start(_ pool: RunnerPool, numberOfMachines: Int) -> Bool {
        let fleet = fleet(pool)
        guard !fleet.isStarted, numberOfMachines > 0 else {
            return false
        }
        if let refusal = refusal(toStart: pool, numberOfMachines: numberOfMachines) {
            startRefusals[pool] = refusal
            return false
        }
        startRefusals[pool] = nil
        return fleet.start(numberOfMachines: numberOfMachines)
    }

    /// Drains the pool: its running jobs finish without replacement and the other pool is untouched.
    public func stop(_ pool: RunnerPool) {
        fleet(pool).stop()
    }

    /// Stops the pool now: replacement is cancelled and the clones it created are deleted.
    public func stopImmediately(_ pool: RunnerPool) {
        fleet(pool).stopImmediately()
    }

    /// Why a start of this pool would be refused, or nil when the saved count and names are allowed.
    public func refusalToStart(_ pool: RunnerPool, numberOfMachines: Int) -> String? {
        refusal(toStart: pool, numberOfMachines: numberOfMachines)
    }
}

private extension VirtualMachinePools {
    func refusal(toStart pool: RunnerPool, numberOfMachines: Int) -> String? {
        let fleet = fleet(pool)
        guard numberOfMachines <= fleet.maximumNumberOfMachines else {
            return "\(pool.title) allows at most \(fleet.maximumNumberOfMachines) virtual machines"
        }
        guard fleet.hasTemplate else {
            return nil
        }
        let otherPool: RunnerPool = pool == .macOS ? .linux : .macOS
        let other = self.fleet(otherPool)
        // Clones are deleted by name, so two pools must never be able to produce the same name.
        let names = Set([fleet.templateName] + fleet.slotNames(numberOfMachines: numberOfMachines))
        if let manual = names.subtracting([fleet.templateName]).intersection(protectedNames()).min() {
            return "\(pool.title) would clone and later delete \(manual), a manual VM in this library. "
                + "Select a different template or remove \(manual) from Manual VMs"
        }
        let otherNames = other.slotNamesInUse.union(other.hasTemplate ? [other.templateName] : [])
        if let clash = names.intersection(otherNames).min() {
            return "\(pool.title) and \(otherPool.title) would both use the virtual machine name \(clash). Select different templates"
        }
        let runnerName = normalized(customRunnerName(pool))
        if other.hasTemplate, !runnerName.isEmpty, runnerName == normalized(customRunnerName(otherPool)) {
            return "\(pool.title) and \(otherPool.title) use the same runner name. Give each pool its own runner name"
        }
        return nil
    }

    func normalized(_ runnerName: String) -> String {
        runnerName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}
