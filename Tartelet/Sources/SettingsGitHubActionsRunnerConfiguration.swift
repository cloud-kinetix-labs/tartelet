import GitHubDomain
import SettingsDomain
import VirtualMachineDomain

struct SettingsGitHubActionsRunnerConfiguration<
    SettingsStoreType: SettingsStore
>: GitHubActionsRunnerConfiguration {
    let settingsStore: SettingsStoreType
    let pool: RunnerPool
    var runnerDisableDefaultLabels: Bool {
        settingsStore[pool: pool, \.runnerDisableDefaultLabels]
    }
    var runnerDisableUpdates: Bool {
        settingsStore[pool: pool, \.runnerDisableUpdates]
    }
    var runnerScope: GitHubRunnerScope {
        settingsStore.githubRunnerScope
    }
    var runnerLabels: String {
        settingsStore[pool: pool, \.runnerLabels]
    }
    var runnerGroup: String {
        settingsStore[pool: pool, \.runnerGroup]
    }
    var runnerName: String {
        settingsStore[pool: pool, \.runnerName]
    }
}
