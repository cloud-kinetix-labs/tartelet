import GitHubDomain
import HistoryDomain
import LoggingDomain
import Observation
import SettingsDomain
import SwiftUI
import VirtualMachineDomain

public struct SettingsScene<SettingsStoreType: SettingsStore & Observable>: Scene {
    private let settingsStore: SettingsStoreType
    private let gitHubCredentialsStore: GitHubCredentialsStore
    private let virtualMachineSSHCredentialsStores: [RunnerPool: VirtualMachineSSHCredentialsStore]
    private let virtualMachinesSourceNameRepository: VirtualMachineSourceNameRepository
    private let logExporter: LogExporter
    private let pools: VirtualMachinePools
    private let maximumLinuxCount: Int
    private let readCapacity: HostCapacityReader
    private let jobHistory: JobHistory
    private let editor: VirtualMachineEditor
    private let manualMachines: ManualMachines
    private var isSettingsEnabled: Bool {
        !pools.isAnyStarted && !editor.isStarted
    }

    public init(
        settingsStore: SettingsStoreType,
        gitHubCredentialsStore: GitHubCredentialsStore,
        virtualMachineSSHCredentialsStores: [RunnerPool: VirtualMachineSSHCredentialsStore],
        virtualMachinesSourceNameRepository: VirtualMachineSourceNameRepository,
        logExporter: LogExporter,
        pools: VirtualMachinePools,
        maximumLinuxCount: Int,
        readCapacity: @escaping HostCapacityReader,
        jobHistory: JobHistory,
        editor: VirtualMachineEditor,
        manualMachines: ManualMachines
    ) {
        self.manualMachines = manualMachines
        self.jobHistory = jobHistory
        self.settingsStore = settingsStore
        self.gitHubCredentialsStore = gitHubCredentialsStore
        self.virtualMachineSSHCredentialsStores = virtualMachineSSHCredentialsStores
        self.virtualMachinesSourceNameRepository = virtualMachinesSourceNameRepository
        self.logExporter = logExporter
        self.pools = pools
        self.maximumLinuxCount = maximumLinuxCount
        self.readCapacity = readCapacity
        self.editor = editor
    }

    public var body: some Scene {
        Settings {
            SettingsView(
                settingsStore: settingsStore,
                gitHubCredentialsStore: gitHubCredentialsStore,
                virtualMachineSSHCredentialsStores: virtualMachineSSHCredentialsStores,
                virtualMachinesSourceNameRepository: virtualMachinesSourceNameRepository,
                logExporter: logExporter,
                maximumLinuxCount: maximumLinuxCount,
                readCapacity: readCapacity,
                isSettingsEnabled: isSettingsEnabled,
                manualMachines: manualMachines,
                isPoolSettingsEnabled: { pool in
                    !pools.fleet(pool).isStarted && !(pool == .macOS && editor.isStarted)
                }
            )
            .environment(jobHistory)
        }
    }
}
