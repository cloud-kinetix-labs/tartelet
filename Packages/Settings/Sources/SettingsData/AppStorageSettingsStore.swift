import GitHubDomain
import SettingsDomain
import SwiftUI
import VirtualMachineDomain

@Observable
public final class AppStorageSettingsStore: SettingsStore {
    private enum AppStorageKey {
        static let applicationUIMode = "applicationUIMode"
        static let tartHomeFolderURL = "tartHomeFolderURL"
        static let virtualMachine = "virtualMachine"
        static let numberOfVirtualMachines = "numberOfVirtualMachines"
        // The previous release only offers one or two Macs, so a disabled Mac pool is kept apart from the count it reads.
        static let macOSPoolDisabled = "macOS.disabled"
        static let startVirtualMachinesOnLaunch = "startVirtualMachinesOnLaunch"
        static let launchAtLogin = "launchAtLogin"
        static let keepAwake = "keepAwake"
        static let runnersServedElsewhere = "runnersServedElsewhere"
        static let highestStartPressure = "highestStartPressure"
        static let cpuOvercommit = "cpuOvercommit"
        static let controlReadOnlyUsers = "control.readOnlyUsers"
        static let analyticsHookRepositories = "analytics.hooks.repositories"
        static let analyticsHookTemplates = "analytics.hooks.templates"
        static let autotune = "autotune"
        static let gitHubPrivateKeyName = "gitHubPrivateKeyName"
        static let gitHubRunnerDisableUpdates = "gitHubRunnerDisableUpdates"
        static let gitHubRunnerLabels = "gitHubRunnerLabels"
        static let gitHubRunnerGroup = "gitHubRunnerGroup"
        static let gitHubRunnerName = "gitHubRunnerName"
        static let gitHubRunnerDisableDefaultLabels = "gitHubRunnerDisableDefaultLabels"
        static let githubRunnerScope = "githubRunnerScope"
        // The macOS pool keeps the keys above. Linux keys are new, so an upgrade finds none and starts at zero.
        static let linuxVirtualMachine = "linux.virtualMachine"
        static let numberOfLinuxVirtualMachines = "linux.numberOfVirtualMachines"
        static let linuxGitHubRunnerDisableUpdates = "linux.gitHubRunnerDisableUpdates"
        static let linuxGitHubRunnerLabels = "linux.gitHubRunnerLabels"
        static let linuxGitHubRunnerGroup = "linux.gitHubRunnerGroup"
        static let linuxGitHubRunnerName = "linux.gitHubRunnerName"
        static let linuxGitHubRunnerDisableDefaultLabels = "linux.gitHubRunnerDisableDefaultLabels"
    }

    public var applicationUIMode: ApplicationUIMode {
        get {
            access(keyPath: \.applicationUIMode)
            return userDefaults.getRawRepresentable(
                ApplicationUIMode.self,
                forKey: AppStorageKey.applicationUIMode
            ) ?? .dockAndMenuBar
        }
        set {
            withMutation(keyPath: \.applicationUIMode) {
                userDefaults.setRawRepresentable(newValue, forKey: AppStorageKey.applicationUIMode)
            }
        }
    }
    public var tartHomeFolderURL: URL? {
        get {
            access(keyPath: \.tartHomeFolderURL)
            return userDefaults.url(forKey: AppStorageKey.tartHomeFolderURL)
        }
        set {
            withMutation(keyPath: \.tartHomeFolderURL) {
                userDefaults.set(newValue, forKey: AppStorageKey.tartHomeFolderURL)
            }
        }
    }
    public var virtualMachine: SettingsDomain.VirtualMachine {
        get {
            access(keyPath: \.virtualMachine)
            return userDefaults.getRawRepresentable(
                VirtualMachine.self,
                forKey: AppStorageKey.virtualMachine
            ) ?? .unknown
        }
        set {
            withMutation(keyPath: \.virtualMachine) {
                userDefaults.setRawRepresentable(newValue, forKey: AppStorageKey.virtualMachine)
            }
        }
    }
    public var numberOfVirtualMachines: Int {
        get {
            access(keyPath: \.numberOfVirtualMachines)
            guard !userDefaults.bool(forKey: AppStorageKey.macOSPoolDisabled) else {
                return 0
            }
            guard let value = userDefaults.object(forKey: AppStorageKey.numberOfVirtualMachines) as? Int else {
                return 1
            }
            return value
        }
        set {
            withMutation(keyPath: \.numberOfVirtualMachines) {
                if newValue > 0 {
                    userDefaults.setValue(newValue, forKey: AppStorageKey.numberOfVirtualMachines)
                    userDefaults.removeObject(forKey: AppStorageKey.macOSPoolDisabled)
                } else {
                    userDefaults.set(true, forKey: AppStorageKey.macOSPoolDisabled)
                }
            }
        }
    }
    public var startVirtualMachinesOnLaunch: Bool {
        get {
            access(keyPath: \.startVirtualMachinesOnLaunch)
            return userDefaults.bool(forKey: AppStorageKey.startVirtualMachinesOnLaunch)
        }
        set {
            withMutation(keyPath: \.startVirtualMachinesOnLaunch) {
                userDefaults.setValue(newValue, forKey: AppStorageKey.startVirtualMachinesOnLaunch)
            }
        }
    }
    public var launchAtLogin: Bool {
        get {
            access(keyPath: \.launchAtLogin)
            return userDefaults.bool(forKey: AppStorageKey.launchAtLogin)
        }
        set {
            withMutation(keyPath: \.launchAtLogin) {
                userDefaults.setValue(newValue, forKey: AppStorageKey.launchAtLogin)
            }
        }
    }
    public var keepAwake: Bool {
        get {
            access(keyPath: \.keepAwake)
            return userDefaults.bool(forKey: AppStorageKey.keepAwake)
        }
        set {
            withMutation(keyPath: \.keepAwake) {
                userDefaults.setValue(newValue, forKey: AppStorageKey.keepAwake)
            }
        }
    }
    public var runnersServedElsewhere: Bool {
        get {
            access(keyPath: \.runnersServedElsewhere)
            return userDefaults.bool(forKey: AppStorageKey.runnersServedElsewhere)
        }
        set {
            withMutation(keyPath: \.runnersServedElsewhere) {
                userDefaults.setValue(newValue, forKey: AppStorageKey.runnersServedElsewhere)
            }
        }
    }
    public var highestStartPressure: MemoryPressure {
        get {
            access(keyPath: \.highestStartPressure)
            // Critical is never stored as a choice; a value that is not normal or warning reads as the default.
            let key = AppStorageKey.highestStartPressure
            return userDefaults.getRawRepresentable(MemoryPressure.self, forKey: key) == .warning ? .warning : .normal
        }
        set {
            withMutation(keyPath: \.highestStartPressure) {
                userDefaults.setRawRepresentable(min(newValue, .warning), forKey: AppStorageKey.highestStartPressure)
            }
        }
    }
    public var cpuOvercommit: Int {
        get {
            access(keyPath: \.cpuOvercommit)
            return min(max(userDefaults.integer(forKey: AppStorageKey.cpuOvercommit), 1), 4)
        }
        set {
            withMutation(keyPath: \.cpuOvercommit) {
                userDefaults.setValue(min(max(newValue, 1), 4), forKey: AppStorageKey.cpuOvercommit)
            }
        }
    }
    public var controlReadOnlyUsers: String {
        get {
            access(keyPath: \.controlReadOnlyUsers)
            return userDefaults.string(forKey: AppStorageKey.controlReadOnlyUsers) ?? ""
        }
        set {
            withMutation(keyPath: \.controlReadOnlyUsers) {
                userDefaults.setValue(newValue, forKey: AppStorageKey.controlReadOnlyUsers)
            }
        }
    }
    public var gitHubPrivateKeyName: String? {
        get {
            access(keyPath: \.gitHubPrivateKeyName)
            return userDefaults.string(forKey: AppStorageKey.gitHubPrivateKeyName)
        }
        set {
            withMutation(keyPath: \.gitHubPrivateKeyName) {
                userDefaults.setValue(newValue, forKey: AppStorageKey.gitHubPrivateKeyName)
            }
        }
    }
    public var gitHubRunnerDisableUpdates: Bool {
        get {
            access(keyPath: \.gitHubRunnerDisableUpdates)
            return userDefaults.bool(forKey: AppStorageKey.gitHubRunnerDisableUpdates)
        }
        set {
            withMutation(keyPath: \.gitHubRunnerDisableUpdates) {
                userDefaults.setValue(newValue, forKey: AppStorageKey.gitHubRunnerDisableUpdates)
            }
        }
    }
    public var gitHubRunnerLabels: String {
        get {
            access(keyPath: \.gitHubRunnerLabels)
            return userDefaults.string(forKey: AppStorageKey.gitHubRunnerLabels) ?? "tartelet"
        }
        set {
            withMutation(keyPath: \.gitHubRunnerLabels) {
                userDefaults.setValue(newValue, forKey: AppStorageKey.gitHubRunnerLabels)
            }
        }
    }
    public var gitHubRunnerGroup: String {
        get {
            access(keyPath: \.gitHubRunnerGroup)
            return userDefaults.string(forKey: AppStorageKey.gitHubRunnerGroup) ?? ""
        }
        set {
            withMutation(keyPath: \.gitHubRunnerGroup) {
                userDefaults.setValue(newValue, forKey: AppStorageKey.gitHubRunnerGroup)
            }
        }
    }
    public var gitHubRunnerName: String {
        get {
            access(keyPath: \.gitHubRunnerName)
            return userDefaults.string(forKey: AppStorageKey.gitHubRunnerName) ?? ""
        }
        set {
            withMutation(keyPath: \.gitHubRunnerName) {
                userDefaults.setValue(newValue, forKey: AppStorageKey.gitHubRunnerName)
            }
        }
    }
    public var gitHubRunnerDisableDefaultLabels: Bool {
        get {
            access(keyPath: \.gitHubRunnerDisableDefaultLabels)
            return userDefaults.bool(forKey: AppStorageKey.gitHubRunnerDisableDefaultLabels)
        }
        set {
            withMutation(keyPath: \.gitHubRunnerDisableDefaultLabels) {
                userDefaults.setValue(newValue, forKey: AppStorageKey.gitHubRunnerDisableDefaultLabels)
            }
        }
    }
    public var githubRunnerScope: GitHubRunnerScope {
        get {
            access(keyPath: \.githubRunnerScope)
            return userDefaults.getRawRepresentable(
                GitHubRunnerScope.self,
                forKey: AppStorageKey.githubRunnerScope
            ) ?? .organization
        }
        set {
            withMutation(keyPath: \.githubRunnerScope) {
                userDefaults.setRawRepresentable(newValue, forKey: AppStorageKey.githubRunnerScope)
            }
        }
    }
    public var linuxVirtualMachine: SettingsDomain.VirtualMachine {
        get {
            access(keyPath: \.linuxVirtualMachine)
            return userDefaults.getRawRepresentable(
                VirtualMachine.self,
                forKey: AppStorageKey.linuxVirtualMachine
            ) ?? .unknown
        }
        set {
            withMutation(keyPath: \.linuxVirtualMachine) {
                userDefaults.setRawRepresentable(newValue, forKey: AppStorageKey.linuxVirtualMachine)
            }
        }
    }
    public var numberOfLinuxVirtualMachines: Int {
        get {
            access(keyPath: \.numberOfLinuxVirtualMachines)
            return userDefaults.integer(forKey: AppStorageKey.numberOfLinuxVirtualMachines)
        }
        set {
            withMutation(keyPath: \.numberOfLinuxVirtualMachines) {
                userDefaults.setValue(max(newValue, 0), forKey: AppStorageKey.numberOfLinuxVirtualMachines)
            }
        }
    }
    public var linuxGitHubRunnerDisableUpdates: Bool {
        get {
            access(keyPath: \.linuxGitHubRunnerDisableUpdates)
            return userDefaults.bool(forKey: AppStorageKey.linuxGitHubRunnerDisableUpdates)
        }
        set {
            withMutation(keyPath: \.linuxGitHubRunnerDisableUpdates) {
                userDefaults.setValue(newValue, forKey: AppStorageKey.linuxGitHubRunnerDisableUpdates)
            }
        }
    }
    public var linuxGitHubRunnerLabels: String {
        get {
            access(keyPath: \.linuxGitHubRunnerLabels)
            return userDefaults.string(forKey: AppStorageKey.linuxGitHubRunnerLabels) ?? "tartelet-linux"
        }
        set {
            withMutation(keyPath: \.linuxGitHubRunnerLabels) {
                userDefaults.setValue(newValue, forKey: AppStorageKey.linuxGitHubRunnerLabels)
            }
        }
    }
    public var linuxGitHubRunnerGroup: String {
        get {
            access(keyPath: \.linuxGitHubRunnerGroup)
            return userDefaults.string(forKey: AppStorageKey.linuxGitHubRunnerGroup) ?? ""
        }
        set {
            withMutation(keyPath: \.linuxGitHubRunnerGroup) {
                userDefaults.setValue(newValue, forKey: AppStorageKey.linuxGitHubRunnerGroup)
            }
        }
    }
    public var linuxGitHubRunnerName: String {
        get {
            access(keyPath: \.linuxGitHubRunnerName)
            return userDefaults.string(forKey: AppStorageKey.linuxGitHubRunnerName) ?? ""
        }
        set {
            withMutation(keyPath: \.linuxGitHubRunnerName) {
                userDefaults.setValue(newValue, forKey: AppStorageKey.linuxGitHubRunnerName)
            }
        }
    }
    public var linuxGitHubRunnerDisableDefaultLabels: Bool {
        get {
            access(keyPath: \.linuxGitHubRunnerDisableDefaultLabels)
            return userDefaults.bool(forKey: AppStorageKey.linuxGitHubRunnerDisableDefaultLabels)
        }
        set {
            withMutation(keyPath: \.linuxGitHubRunnerDisableDefaultLabels) {
                userDefaults.setValue(newValue, forKey: AppStorageKey.linuxGitHubRunnerDisableDefaultLabels)
            }
        }
    }

    private let userDefaults: UserDefaults

    public init(userDefaults: UserDefaults = .standard) {
        self.userDefaults = userDefaults
    }
}

extension AppStorageSettingsStore {
    public var analyticsHookRepositories: String {
        get {
            access(keyPath: \.analyticsHookRepositories)
            return userDefaults.string(forKey: AppStorageKey.analyticsHookRepositories) ?? ""
        }
        set {
            withMutation(keyPath: \.analyticsHookRepositories) {
                userDefaults.setValue(newValue, forKey: AppStorageKey.analyticsHookRepositories)
            }
        }
    }

    public var analyticsHookTemplates: String {
        get {
            access(keyPath: \.analyticsHookTemplates)
            return userDefaults.string(forKey: AppStorageKey.analyticsHookTemplates) ?? ""
        }
        set {
            withMutation(keyPath: \.analyticsHookTemplates) {
                userDefaults.setValue(newValue, forKey: AppStorageKey.analyticsHookTemplates)
            }
        }
    }

    /// An unreadable value reads as the default, which is off.
    public var autotune: AutotuneSettings {
        get {
            access(keyPath: \.autotune)
            return userDefaults.data(forKey: AppStorageKey.autotune)
                .flatMap { try? JSONDecoder().decode(AutotuneSettings.self, from: $0) } ?? AutotuneSettings()
        }
        set {
            withMutation(keyPath: \.autotune) {
                userDefaults.setValue(try? JSONEncoder().encode(newValue), forKey: AppStorageKey.autotune)
            }
        }
    }
}

private extension UserDefaults {
    func getRawRepresentable<T: RawRepresentable>(
        _ type: T.Type,
        forKey key: String
    ) -> T? where T.RawValue == String {
        guard let rawValue = string(forKey: key) else {
            return nil
        }
        return T(rawValue: rawValue)
    }

    func setRawRepresentable<T: RawRepresentable>(
        _ value: T,
        forKey key: String
    ) where T.RawValue == String {
        setValue(value.rawValue, forKey: key)
    }
}
