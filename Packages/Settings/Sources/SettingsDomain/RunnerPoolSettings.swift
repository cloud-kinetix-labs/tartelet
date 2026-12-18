import VirtualMachineDomain

/// The settings each runner pool owns. The macOS pool keeps the keys Tartelet has always used,
/// so an upgrade needs no migration and a downgrade still finds the original Mac setup.
public struct RunnerPoolSettings<Store: SettingsStore> {
    public let virtualMachine: ReferenceWritableKeyPath<Store, VirtualMachine>
    public let numberOfVirtualMachines: ReferenceWritableKeyPath<Store, Int>
    public let runnerDisableUpdates: ReferenceWritableKeyPath<Store, Bool>
    public let runnerLabels: ReferenceWritableKeyPath<Store, String>
    public let runnerGroup: ReferenceWritableKeyPath<Store, String>
    public let runnerName: ReferenceWritableKeyPath<Store, String>
    public let runnerDisableDefaultLabels: ReferenceWritableKeyPath<Store, Bool>
}

public extension SettingsStore {
    static func settings(for pool: RunnerPool) -> RunnerPoolSettings<Self> {
        switch pool {
        case .macOS:
            RunnerPoolSettings(
                virtualMachine: \.virtualMachine,
                numberOfVirtualMachines: \.numberOfVirtualMachines,
                runnerDisableUpdates: \.gitHubRunnerDisableUpdates,
                runnerLabels: \.gitHubRunnerLabels,
                runnerGroup: \.gitHubRunnerGroup,
                runnerName: \.gitHubRunnerName,
                runnerDisableDefaultLabels: \.gitHubRunnerDisableDefaultLabels
            )
        case .linux:
            RunnerPoolSettings(
                virtualMachine: \.linuxVirtualMachine,
                numberOfVirtualMachines: \.numberOfLinuxVirtualMachines,
                runnerDisableUpdates: \.linuxGitHubRunnerDisableUpdates,
                runnerLabels: \.linuxGitHubRunnerLabels,
                runnerGroup: \.linuxGitHubRunnerGroup,
                runnerName: \.linuxGitHubRunnerName,
                runnerDisableDefaultLabels: \.linuxGitHubRunnerDisableDefaultLabels
            )
        }
    }

    subscript<Value>(pool pool: RunnerPool, keyPath: KeyPath<RunnerPoolSettings<Self>, ReferenceWritableKeyPath<Self, Value>>) -> Value {
        get { self[keyPath: Self.settings(for: pool)[keyPath: keyPath]] }
        set { self[keyPath: Self.settings(for: pool)[keyPath: keyPath]] = newValue }
    }
}

public extension SettingsStore {
    /// Saves an accepted estimate. Only the counts change, and they take effect at each pool's next start.
    func useCounts(_ counts: [RunnerPool: Int]) {
        for (pool, count) in counts {
            self[pool: pool, \.numberOfVirtualMachines] = count
        }
    }
}
