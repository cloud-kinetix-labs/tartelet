import Observation
import SettingsDomain
import SwiftUI
import VirtualMachineDomain

struct GitHubRunnerSettingsView<SettingsStoreType: SettingsStore & Observable>: View {
    @Bindable var settingsStore: SettingsStoreType
    let isPoolSettingsEnabled: (RunnerPool) -> Bool

    @State private var pool: RunnerPool = .macOS
    private var isSettingsEnabled: Bool {
        isPoolSettingsEnabled(pool)
    }

    var body: some View {
        Form {
            Section {
                Toggle(isOn: $settingsStore.runnersServedElsewhere) {
                    Text(L10n.Settings.GithubRunner.servedElsewhere)
                    Text(L10n.Settings.GithubRunner.ServedElsewhere.subtitle)
                }
            }
            Section {
                Picker(L10n.Settings.GithubRunner.pool, selection: $pool) {
                    ForEach(RunnerPool.allCases) { pool in
                        Text(pool.title).tag(pool)
                    }
                }
                .pickerStyle(.segmented)
            }
            Section {
                TextField(
                    L10n.Settings.GithubRunner.name,
                    text: binding(\.runnerName),
                    prompt: Text(githubRunnerNamePrompt)
                )
                .disabled(!isSettingsEnabled)
                Toggle(isOn: binding(\.runnerDisableDefaultLabels)) {
                    Text(L10n.Settings.GithubRunner.disableDefaultLabels)
                }
                .disabled(!isSettingsEnabled)

                TextField(
                    L10n.Settings.GithubRunner.labels,
                    text: binding(\.runnerLabels),
                    prompt: Text(L10n.Settings.GithubRunner.Labels.prompt)
                )
                .disabled(!isSettingsEnabled)
            } footer: {
                Text(L10n.Settings.GithubRunner.Labels.footer)
            }
            Section {
                TextField(
                    L10n.Settings.GithubRunner.group,
                    text: binding(\.runnerGroup),
                    prompt: Text(L10n.Settings.GithubRunner.Group.prompt)
                )
                .disabled(!isSettingsEnabled)
            }
            Section {
                Toggle(isOn: binding(\.runnerDisableUpdates)) {
                    Text(L10n.Settings.GithubRunner.disableUpdates)
                    Text(L10n.Settings.GithubRunner.DisableUpdates.subtitle)
                }
                .disabled(!isSettingsEnabled)
            }
        }
        .formStyle(.grouped)
    }

    private func binding<Value>(
        _ keyPath: KeyPath<RunnerPoolSettings<SettingsStoreType>, ReferenceWritableKeyPath<SettingsStoreType, Value>>
    ) -> Binding<Value> {
        Binding(
            get: { settingsStore[pool: pool, keyPath] },
            set: { settingsStore[pool: pool, keyPath] = $0 }
        )
    }

    private var githubRunnerNamePrompt: String {
        switch settingsStore[pool: pool, \.virtualMachine] {
        case .unknown:
            return L10n.Settings.GithubRunner.Name.prompt
        case .virtualMachine(let name):
            return name
        }
    }
}
