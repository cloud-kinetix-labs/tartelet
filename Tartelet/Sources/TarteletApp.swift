import FileSystemData
import LoggingData
import MenuBar
import SettingsDomain
import SettingsUI
import ShellData
import SwiftUI
import VirtualMachineData
import VirtualMachineDomain

struct TarteletApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate

    var body: some Scene {
        MenuBarItem(
            settingsStore: Composers.settingsStore,
            pools: Composers.pools,
            editor: Composers.editor,
            configurationStates: Dictionary(uniqueKeysWithValues: RunnerPool.allCases.map { pool in
                (pool, ConfigurationState(
                    pool: pool,
                    settingsStore: Composers.settingsStore,
                    virtualMachineSSHCredentialsStore: Composers.virtualMachineSSHCredentialsStores[pool]!,
                    githubCredentialsStore: Composers.gitHubCredentialsStore
                ))
            })
        ) { pool, started in
            Composers.loginRestore.record(pool: pool, started: started)
        }
        SettingsScene(
            settingsStore: Composers.settingsStore,
            gitHubCredentialsStore: Composers.gitHubCredentialsStore,
            virtualMachineSSHCredentialsStores: Composers.virtualMachineSSHCredentialsStores,
            virtualMachinesSourceNameRepository: TartVirtualMachineSourceNameRepository(
                tart: Tart(
                    homeProvider: SettingsTartHomeProvider(
                        settingsStore: Composers.settingsStore
                    ),
                    shell: ProcessShell()
                )
            ),
            logExporter: FileLogExporter(
                logger: Composers.logger(subsystem: "FileLogExporter"),
                fileSystem: DiskFileSystem()
            ),
            pools: Composers.pools,
            maximumLinuxCount: Composers.maximumLinuxCount,
            readCapacity: { try await Composers.admission.read(templates: $0) },
            jobHistory: Composers.jobHistory,
            editor: Composers.editor,
            manualMachines: Composers.manualMachines
        )
    }
}
