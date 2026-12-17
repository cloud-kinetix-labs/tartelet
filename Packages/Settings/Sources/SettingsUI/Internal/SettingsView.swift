import GitHubDomain
import LoggingDomain
import Observation
import SettingsDomain
import SwiftUI
import VirtualMachineDomain

struct SettingsView<SettingsStoreType: SettingsStore & Observable>: View {
    let settingsStore: SettingsStoreType
    let gitHubCredentialsStore: GitHubCredentialsStore
    let virtualMachineSSHCredentialsStores: [RunnerPool: VirtualMachineSSHCredentialsStore]
    let virtualMachinesSourceNameRepository: VirtualMachineSourceNameRepository
    let logExporter: LogExporter
    let maximumLinuxCount: Int
    let readCapacity: HostCapacityReader
    let isSettingsEnabled: Bool
    let manualMachines: ManualMachines
    let isPoolSettingsEnabled: (RunnerPool) -> Bool

    var body: some View {
        TabView {
            GeneralSettingsView(
                settingsStore: settingsStore,
                logExporter: logExporter
            )
            .tabItem {
                Label(L10n.Settings.general, systemImage: "gear")
            }
            VirtualMachineSettingsView(
                settingsStore: settingsStore,
                credentialsStores: virtualMachineSSHCredentialsStores,
                virtualMachinesSourceNameRepository: virtualMachinesSourceNameRepository,
                maximumLinuxCount: maximumLinuxCount,
                readCapacity: readCapacity,
                isSettingsEnabled: isSettingsEnabled,
                isPoolSettingsEnabled: isPoolSettingsEnabled,
                manualMachines: manualMachines
            )
            .tabItem {
                Label(L10n.Settings.virtualMachine, systemImage: "desktopcomputer")
            }
            GitHubSettingsView(
                settingsStore: settingsStore,
                credentialsStore: gitHubCredentialsStore,
                isSettingsEnabled: isSettingsEnabled
            )
            .tabItem {
                Label {
                    Text(L10n.Settings.github)
                } icon: {
                    Asset.github.swiftUIImage
                }
            }
            GitHubRunnerSettingsView(
                settingsStore: settingsStore,
                isPoolSettingsEnabled: isPoolSettingsEnabled
            )
            .tabItem {
                Label {
                    Text(L10n.Settings.githubRunner)
                } icon: {
                    Asset.githubActions.swiftUIImage
                }
            }
            DocumentationSettingsView()
                .tabItem {
                    Label(L10n.Settings.documentation, systemImage: "text.book.closed")
                }
        }
        .frame(minWidth: 450, maxWidth: 650, minHeight: 250, maxHeight: 450)
    }
}
