import Observation
import SettingsDomain
import SwiftUI
import VirtualMachineDomain

struct VirtualMachineSettingsView<SettingsStoreType: SettingsStore & Observable>: View {
    @Bindable var settingsStore: SettingsStoreType
    let credentialsStores: [RunnerPool: VirtualMachineSSHCredentialsStore]
    let virtualMachinesSourceNameRepository: VirtualMachineSourceNameRepository
    let maximumLinuxCount: Int
    let readCapacity: HostCapacityReader
    let isSettingsEnabled: Bool
    let isPoolSettingsEnabled: (RunnerPool) -> Bool

    @State private var virtualMachineNames: [String] = []
    @State private var isRefreshingVirtualMachines = false

    var body: some View {
        Form {
            CapacityEstimateSection(
                settingsStore: settingsStore,
                readCapacity: readCapacity,
                maximumCounts: [.macOS: VirtualMachineCount.allCases.count - 1, .linux: maximumLinuxCount]
            )
            ForEach(RunnerPool.allCases) { pool in
                if let credentialsStore = credentialsStores[pool] {
                    RunnerPoolSection(
                        settingsStore: settingsStore,
                        pool: pool,
                        credentialsStore: credentialsStore,
                        virtualMachineNames: virtualMachineNames,
                        isRefreshing: isRefreshingVirtualMachines,
                        maximumCount: pool == .macOS ? VirtualMachineCount.allCases.count - 1 : maximumLinuxCount,
                        isEnabled: isPoolSettingsEnabled(pool)
                    ) {
                        Task {
                            await refreshVirtualMachines()
                        }
                    }
                }
            }
            Section {
                Toggle(isOn: $settingsStore.startVirtualMachinesOnLaunch) {
                    Text(L10n.Settings.VirtualMachine.startVirtualMachinesOnAppLaunch)
                }
            } footer: {
                Text(L10n.Settings.VirtualMachine.Count.footer)
            }
            Section {
                TartHomeFolderPicker(
                    folderURL: $settingsStore.tartHomeFolderURL,
                    isEnabled: isSettingsEnabled
                )
            } header: {
                Text(L10n.Settings.VirtualMachine.tartHome)
            } footer: {
                Text(L10n.Settings.VirtualMachine.TartHome.footer)
            }
        }
        .formStyle(.grouped)
        .task {
            await refreshVirtualMachines()
        }
        .onChange(of: settingsStore.tartHomeFolderURL) { _, _ in
            Task {
                await refreshVirtualMachines()
            }
        }
    }
}

private extension VirtualMachineSettingsView {
    @MainActor
    func refreshVirtualMachines() async {
        isRefreshingVirtualMachines = true
        defer {
            isRefreshingVirtualMachines = false
        }
        do {
            virtualMachineNames = try await self.virtualMachinesSourceNameRepository.sourceNames()
            for pool in RunnerPool.allCases where isPoolSettingsEnabled(pool) {
                if case let .virtualMachine(name) = settingsStore[pool: pool, \.virtualMachine],
                   !virtualMachineNames.contains(name) {
                    settingsStore[pool: pool, \.virtualMachine] = .unknown
                }
            }
        } catch {
            #if DEBUG
            print(error)
            #endif
        }
    }
}

/// One pool's template, count and SSH login. The count may change while the pool runs; it takes
/// effect at the pool's next start. The template and login are locked while the pool runs.
private struct RunnerPoolSection<SettingsStoreType: SettingsStore & Observable>: View {
    @Bindable var settingsStore: SettingsStoreType
    let pool: RunnerPool
    let credentialsStore: VirtualMachineSSHCredentialsStore
    let virtualMachineNames: [String]
    let isRefreshing: Bool
    let maximumCount: Int
    let isEnabled: Bool
    let onRefresh: () -> Void

    @State private var sshUsername = ""
    @State private var sshPassword = ""

    var body: some View {
        Section {
            VirtualMachinePicker(
                selection: binding(\.virtualMachine),
                virtualMachineNames: virtualMachineNames,
                isPickerEnabled: isEnabled,
                isRefreshing: isRefreshing,
                onRefresh: onRefresh
            )
            if pool == .macOS {
                VirtualMachineCountPicker(selection: binding(\.numberOfVirtualMachines))
            } else {
                let count = binding(\.numberOfVirtualMachines)
                Stepper(value: count, in: 0 ... max(maximumCount, 0)) {
                    LabeledContent(L10n.Settings.VirtualMachine.count, value: "\(count.wrappedValue)")
                }
            }
            TextField(
                L10n.Settings.VirtualMachine.Ssh.username,
                text: $sshUsername,
                prompt: Text(L10n.Settings.VirtualMachine.Ssh.Username.placeholder)
            )
            .disabled(!isEnabled)
            SecureField(L10n.Settings.VirtualMachine.Ssh.password, text: $sshPassword)
                .disabled(!isEnabled)
        } header: {
            Text(pool.title)
        } footer: {
            Text(L10n.Settings.VirtualMachine.Ssh.footer)
        }
        .onAppear {
            sshUsername = credentialsStore.username ?? ""
            sshPassword = credentialsStore.password ?? ""
        }
        .onChange(of: sshUsername) { _, newValue in
            credentialsStore.setUsername(newValue.isEmpty ? nil : newValue)
        }
        .onChange(of: sshPassword) { _, newValue in
            credentialsStore.setPassword(newValue.isEmpty ? nil : newValue)
        }
    }

    private func binding<Value>(
        _ keyPath: KeyPath<RunnerPoolSettings<SettingsStoreType>, ReferenceWritableKeyPath<SettingsStoreType, Value>>
    ) -> Binding<Value> {
        Binding(
            get: { settingsStore[pool: pool, keyPath] },
            set: { settingsStore[pool: pool, keyPath] = $0 }
        )
    }
}
