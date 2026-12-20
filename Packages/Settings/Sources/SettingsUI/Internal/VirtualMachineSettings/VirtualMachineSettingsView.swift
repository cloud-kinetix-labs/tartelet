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
    let manualMachines: ManualMachines

    @State private var virtualMachineNames: [String] = []
    @State private var isRefreshingVirtualMachines = false

    var body: some View {
        Form {
            CapacityEstimateSection(
                settingsStore: settingsStore,
                readCapacity: readCapacity,
                maximumCounts: [.macOS: VirtualMachineCount.allCases.count - 1, .linux: maximumLinuxCount]
            )
            // Both pools share one section so the estimate, both templates and both counts fit at the default window size.
            Section {
                ForEach(RunnerPool.allCases) { pool in
                    if let credentialsStore = credentialsStores[pool] {
                        RunnerPoolRow(
                            settingsStore: settingsStore,
                            pool: pool,
                            credentialsStore: credentialsStore,
                            virtualMachineNames: virtualMachineNames,
                            maximumCount: pool == .macOS ? VirtualMachineCount.allCases.count - 1 : maximumLinuxCount,
                            isEnabled: isPoolSettingsEnabled(pool)
                        )
                    }
                }
            } header: {
                HStack {
                    Text(L10n.Settings.Capacity.Pools.title)
                    Spacer()
                    RefreshButton(isRefreshing: isRefreshingVirtualMachines) {
                        Task {
                            await refreshVirtualMachines()
                        }
                    }
                }
            } footer: {
                Text(L10n.Settings.VirtualMachine.Count.footer)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            ManualMachinesSection(manualMachines: manualMachines)
            Section {
                Toggle(isOn: $settingsStore.startVirtualMachinesOnLaunch) {
                    Text(L10n.Settings.VirtualMachine.startVirtualMachinesOnAppLaunch)
                }
            } footer: {
                Text(L10n.Settings.VirtualMachine.startOnLaunchFooter)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            Section {
                Toggle(isOn: $settingsStore.keepAwake) {
                    Text(L10n.Settings.VirtualMachine.keepAwake)
                }
            } footer: {
                Text(L10n.Settings.VirtualMachine.keepAwakeFooter)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            Section {
                Toggle(isOn: $settingsStore.launchAtLogin) {
                    Text(L10n.Settings.VirtualMachine.launchAtLogin)
                }
            } footer: {
                Text(L10n.Settings.VirtualMachine.launchAtLoginFooter)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            Section {
                Picker(L10n.Settings.VirtualMachine.Pressure.title, selection: $settingsStore.highestStartPressure) {
                    Text(L10n.Settings.VirtualMachine.Pressure.normal).tag(MemoryPressure.normal)
                    Text(L10n.Settings.VirtualMachine.Pressure.warning).tag(MemoryPressure.warning)
                }
            } footer: {
                Text(L10n.Settings.VirtualMachine.Pressure.footer)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            Section {
                Picker(L10n.Settings.VirtualMachine.Cpu.title, selection: $settingsStore.cpuOvercommit) {
                    Text(L10n.Settings.VirtualMachine.Cpu.none).tag(1)
                    Text(L10n.Settings.VirtualMachine.Cpu.twice).tag(2)
                    Text(L10n.Settings.VirtualMachine.Cpu.thrice).tag(3)
                    Text(L10n.Settings.VirtualMachine.Cpu.four).tag(4)
                }
            } footer: {
                Text(L10n.Settings.VirtualMachine.Cpu.footer)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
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
            // A persistent manual VM is never offered as a runner template, so its disk cannot become a clone source.
            let copies = manualMachines.copyNamesInSelectedLibrary
            virtualMachineNames = try await self.virtualMachinesSourceNameRepository.sourceNames().filter { !copies.contains($0) }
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

/// One pool's template, count and SSH login on a single row. The count may change while the pool runs;
/// it takes effect at the pool's next start. The template and login are locked while the pool runs.
private struct RunnerPoolRow<SettingsStoreType: SettingsStore & Observable>: View {
    @Bindable var settingsStore: SettingsStoreType
    let pool: RunnerPool
    let credentialsStore: VirtualMachineSSHCredentialsStore
    let virtualMachineNames: [String]
    let maximumCount: Int
    let isEnabled: Bool

    @State private var isShowingLogin = false

    var body: some View {
        LabeledContent {
            HStack(spacing: 10) {
                VirtualMachinePicker(
                    selection: binding(\.virtualMachine),
                    virtualMachineNames: virtualMachineNames,
                    isPickerEnabled: isEnabled
                )
                .labelsHidden()
                .accessibilityLabel(L10n.Settings.Capacity.Pools.template(pool.title))
                count
                Button(L10n.Settings.Capacity.Pools.ssh) {
                    isShowingLogin = true
                }
                .accessibilityLabel(L10n.Settings.Capacity.Pools.sshLabel(pool.title))
                .popover(isPresented: $isShowingLogin, arrowEdge: .bottom) {
                    SSHLoginForm(credentialsStore: credentialsStore, isEnabled: isEnabled)
                }
            }
        } label: {
            Text(pool.title)
        }
    }

    @ViewBuilder
    private var count: some View {
        let count = binding(\.numberOfVirtualMachines)
        if pool == .macOS {
            VirtualMachineCountPicker(selection: count)
                .labelsHidden()
                .fixedSize()
                .accessibilityLabel(L10n.Settings.Capacity.Pools.count(pool.title))
        } else {
            HStack(spacing: 8) {
                Text("\(count.wrappedValue)")
                    .monospacedDigit()
                    .frame(minWidth: 24, alignment: .trailing)
                    .accessibilityHidden(true)
                Stepper(L10n.Settings.Capacity.Pools.count(pool.title), value: count, in: 0 ... max(maximumCount, 0))
                    .labelsHidden()
                    .accessibilityValue("\(count.wrappedValue)")
            }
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

private struct SSHLoginForm: View {
    let credentialsStore: VirtualMachineSSHCredentialsStore
    let isEnabled: Bool

    @State private var sshUsername = ""
    @State private var sshPassword = ""

    var body: some View {
        Form {
            TextField(
                L10n.Settings.VirtualMachine.Ssh.username,
                text: $sshUsername,
                prompt: Text(L10n.Settings.VirtualMachine.Ssh.Username.placeholder)
            )
            SecureField(L10n.Settings.VirtualMachine.Ssh.password, text: $sshPassword)
            Text(L10n.Settings.VirtualMachine.Ssh.footer)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .disabled(!isEnabled)
        .padding()
        .frame(width: 340)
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
}
