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
    var analyticsHooksEnabled: Bool {
        let repositories = settingsStore.analyticsHookRepositories
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        if !repositories.isEmpty {
            return true
        }
        let templates = settingsStore.analyticsHookTemplates
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard let template = settingsStore[pool: pool, \.virtualMachine].templateName else {
            return false
        }
        return templates.contains(template)
    }
}

private extension SettingsDomain.VirtualMachine {
    var templateName: String? {
        if case let .virtualMachine(name) = self {
            return name
        }
        return nil
    }
}
