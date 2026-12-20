import ControlProtocol
import Foundation
import GitHubDomain
import HistoryDomain
import SettingsDomain
import VirtualMachineDomain

/// Every setting `settings get` reports, including secrets as set or unset.
struct SettingsSnapshot: Equatable {
    var applicationUIMode: ApplicationUIMode
    var tartHome: String?
    var startPoolsAtLaunch: Bool
    var launchAtLogin: Bool
    var keepAwake: Bool
    var runnersServedElsewhere: Bool
    var highestStartPressure: MemoryPressure
    var cpuOvercommit: Int
    var controlReadOnlyUsers: String
    var analyticsHookRepositories: String
    var analyticsHookTemplates: String
    var autotune: AutotuneSettings
    var githubRunnerScope: GitHubRunnerScope
    var gitHubPrivateKeyName: String?
    var organization: String?
    var owner: String?
    var repository: String?
    var macOSTemplate: SettingsDomain.VirtualMachine
    var linuxTemplate: SettingsDomain.VirtualMachine
    var macOSCount: Int
    var linuxCount: Int
    var macOSRunnerName: String
    var linuxRunnerName: String
    var macOSRunnerLabels: String
    var linuxRunnerLabels: String
    var macOSRunnerGroup: String
    var linuxRunnerGroup: String
    var macOSDisableDefaultLabels: Bool
    var linuxDisableDefaultLabels: Bool
    var macOSDisableUpdates: Bool
    var linuxDisableUpdates: Bool
    var appID: Secret
    var privateKey: Secret
    var macOSSSH: Secret
    var linuxSSH: Secret

    var values: [String: SettingsJSON] {
        baseValues.merging(autotuneValues) { first, _ in first }
    }

    private var baseValues: [String: SettingsJSON] {
        [
            "applicationUIMode": .string(applicationUIMode.rawValue),
            "tartHome": tartHome.map(SettingsJSON.string) ?? .null,
            "startPoolsAtLaunch": .bool(startPoolsAtLaunch),
            "launchAtLogin": .bool(launchAtLogin),
            "keepAwake": .bool(keepAwake),
            "runnersServedElsewhere": .bool(runnersServedElsewhere),
            "highestStartPressure": .string(highestStartPressure.rawValue),
            "cpuOvercommit": .integer(cpuOvercommit),
            "control.readOnlyUsers": .string(controlReadOnlyUsers),
            "analytics.hooks.repositories": .string(analyticsHookRepositories),
            "analytics.hooks.templates": .string(analyticsHookTemplates),
            "githubRunnerScope": .string(githubRunnerScope.rawValue),
            "gitHub.privateKeyName": gitHubPrivateKeyName.map(SettingsJSON.string) ?? .null,
            "gitHub.organization": organization.map(SettingsJSON.string) ?? .null,
            "gitHub.owner": owner.map(SettingsJSON.string) ?? .null,
            "gitHub.repository": repository.map(SettingsJSON.string) ?? .null,
            "gitHub.appID": .string(appID.rawValue),
            "gitHub.privateKey": .string(privateKey.rawValue),
            "macOS.template": .string(Self.templateName(macOSTemplate)),
            "linux.template": .string(Self.templateName(linuxTemplate)),
            "macOS.count": .integer(macOSCount),
            "linux.count": .integer(linuxCount),
            "macOS.runnerName": .string(macOSRunnerName),
            "linux.runnerName": .string(linuxRunnerName),
            "macOS.runnerLabels": .string(macOSRunnerLabels),
            "linux.runnerLabels": .string(linuxRunnerLabels),
            "macOS.runnerGroup": .string(macOSRunnerGroup),
            "linux.runnerGroup": .string(linuxRunnerGroup),
            "macOS.runnerDisableDefaultLabels": .bool(macOSDisableDefaultLabels),
            "linux.runnerDisableDefaultLabels": .bool(linuxDisableDefaultLabels),
            "macOS.runnerDisableUpdates": .bool(macOSDisableUpdates),
            "linux.runnerDisableUpdates": .bool(linuxDisableUpdates),
            "macOS.sshLogin": .string(macOSSSH.rawValue),
            "linux.sshLogin": .string(linuxSSH.rawValue)
        ]
    }

    init(store: some SettingsStore, gitHub: GitHubCredentialsStore, ssh: [RunnerPool: VirtualMachineSSHCredentialsStore]) {
        applicationUIMode = store.applicationUIMode
        tartHome = store.tartHomeFolderURL?.path(percentEncoded: false)
        startPoolsAtLaunch = store.startVirtualMachinesOnLaunch
        launchAtLogin = store.launchAtLogin
        keepAwake = store.keepAwake
        runnersServedElsewhere = store.runnersServedElsewhere
        highestStartPressure = store.highestStartPressure
        cpuOvercommit = store.cpuOvercommit
        controlReadOnlyUsers = store.controlReadOnlyUsers
        analyticsHookRepositories = store.analyticsHookRepositories
        analyticsHookTemplates = store.analyticsHookTemplates
        autotune = store.autotune
        githubRunnerScope = store.githubRunnerScope
        gitHubPrivateKeyName = store.gitHubPrivateKeyName
        organization = gitHub.organizationName
        owner = gitHub.ownerName
        repository = gitHub.repositoryName
        macOSTemplate = store[pool: .macOS, \.virtualMachine]
        linuxTemplate = store[pool: .linux, \.virtualMachine]
        macOSCount = store[pool: .macOS, \.numberOfVirtualMachines]
        linuxCount = store[pool: .linux, \.numberOfVirtualMachines]
        macOSRunnerName = store[pool: .macOS, \.runnerName]
        linuxRunnerName = store[pool: .linux, \.runnerName]
        macOSRunnerLabels = store[pool: .macOS, \.runnerLabels]
        linuxRunnerLabels = store[pool: .linux, \.runnerLabels]
        macOSRunnerGroup = store[pool: .macOS, \.runnerGroup]
        linuxRunnerGroup = store[pool: .linux, \.runnerGroup]
        macOSDisableDefaultLabels = store[pool: .macOS, \.runnerDisableDefaultLabels]
        linuxDisableDefaultLabels = store[pool: .linux, \.runnerDisableDefaultLabels]
        macOSDisableUpdates = store[pool: .macOS, \.runnerDisableUpdates]
        linuxDisableUpdates = store[pool: .linux, \.runnerDisableUpdates]
        appID = Secret(isSet: !(gitHub.appId ?? "").isEmpty)
        privateKey = Secret(isSet: gitHub.privateKey != nil)
        macOSSSH = Self.sshSecret(ssh[.macOS])
        linuxSSH = Self.sshSecret(ssh[.linux])
    }

    mutating func apply(_ key: String, _ raw: String, maxima: [RunnerPool: Int]) throws {
        if Self.secretKeys.contains(key) {
            throw SettingsCommandError.refused(key, "\(key) is a secret; it is reported only as set or unset, and is not written by settings set.")
        }
        guard values[key] != nil else {
            throw SettingsCommandError.notFound(key)
        }
        if try applyGeneral(key, raw) || applyGitHub(key, raw) || applyPool(key, raw, maxima: maxima)
            || applyAutotune(key, raw, maxima: maxima) {
            return
        }
        throw SettingsCommandError.notFound(key)
    }

    func validateLocks(changedFrom before: Self, pools: VirtualMachinePools, editorStarted: Bool) throws {
        let settingsLocked = pools.isAnyStarted || editorStarted
        if tartHome != before.tartHome, settingsLocked {
            throw SettingsCommandError.refused("tartHome", "tartHome cannot change while a pool or the template editor is running.")
        }
        let gitHubKeys: [(String, Bool)] = [
            ("gitHub.organization", organization != before.organization),
            ("gitHub.owner", owner != before.owner),
            ("gitHub.repository", repository != before.repository)
        ]
        if settingsLocked, let locked = gitHubKeys.first(where: \.1) {
            throw SettingsCommandError.refused(locked.0, "\(locked.0) cannot change while a pool or the template editor is running.")
        }
        try lockPool(.macOS, changedFrom: before, started: pools.fleet(.macOS).isStarted || editorStarted)
        try lockPool(.linux, changedFrom: before, started: pools.fleet(.linux).isStarted)
    }

    func validateConflicts(changed: Set<String>) throws {
        if githubRunnerScope == .organization {
            if changed.contains("gitHub.owner") {
                throw SettingsCommandError.conflict("gitHub.owner", "gitHub.owner applies only when githubRunnerScope is repo.")
            }
            if changed.contains("gitHub.repository") {
                throw SettingsCommandError.conflict("gitHub.repository", "gitHub.repository applies only when githubRunnerScope is repo.")
            }
        }
        if githubRunnerScope == .repo, changed.contains("gitHub.organization") {
            throw SettingsCommandError.conflict(
                "gitHub.organization", "gitHub.organization applies only when githubRunnerScope is organization."
            )
        }
    }

    func diff(to proposed: Self, keys: [String]) -> [SettingsDiffEntry] {
        keys.compactMap { key in
            let old = values[key] ?? .null
            let new = proposed.values[key] ?? .null
            return old == new ? nil : SettingsDiffEntry(key: key, old: old, new: new)
        }
    }

    func restore(store: some SettingsStore, gitHub: GitHubCredentialsStore) {
        for key in values.keys.sorted() where !Self.secretKeys.contains(key) && key != "gitHub.privateKeyName" {
            write(key, to: store, gitHub: gitHub)
        }
        store.gitHubPrivateKeyName = gitHubPrivateKeyName
    }
}

extension SettingsSnapshot {
    mutating func applyGeneral(_ key: String, _ raw: String) throws -> Bool {
        switch key {
        case "applicationUIMode":
            guard let mode = ApplicationUIMode(rawValue: raw) else {
                throw SettingsCommandError.invalidValue(key, "\(key) needs dock, menuBar or dockAndMenuBar")
            }
            applicationUIMode = mode
        case "tartHome":
            tartHome = try Self.folder(raw, key: key)
        case "startPoolsAtLaunch":
            startPoolsAtLaunch = try Self.bool(raw, key: key)
        case "launchAtLogin":
            launchAtLogin = try Self.bool(raw, key: key)
        case "keepAwake":
            keepAwake = try Self.bool(raw, key: key)
        case "runnersServedElsewhere":
            runnersServedElsewhere = try Self.bool(raw, key: key)
        case "highestStartPressure":
            guard let pressure = MemoryPressure(rawValue: raw), pressure != .critical else {
                throw SettingsCommandError.invalidValue(key, "\(key) needs normal or warning")
            }
            highestStartPressure = pressure
        case "cpuOvercommit":
            cpuOvercommit = try Self.bounded(raw, key: key, range: 1 ... 4)
        case "control.readOnlyUsers":
            if let unknown = ControlAccess.unknownName(in: raw) {
                throw SettingsCommandError.invalidValue(key, "\(key) names local users; \(unknown) is not a local user")
            }
            controlReadOnlyUsers = ControlAccess.stored(raw)
        case "analytics.hooks.repositories":
            for token in HookOptIn.tokens(in: raw) where HookReportParser.repository(token) == nil {
                throw SettingsCommandError.invalidValue(key, "\(key) takes comma-separated owner/name values")
            }
            analyticsHookRepositories = HookOptIn.storedRepositories(raw)
        case "analytics.hooks.templates":
            analyticsHookTemplates = HookOptIn.storedTemplates(raw)
        default:
            return false
        }
        return true
    }

    mutating func applyGitHub(_ key: String, _ raw: String) throws -> Bool {
        switch key {
        case "githubRunnerScope":
            guard let scope = GitHubRunnerScope(rawValue: raw) else {
                throw SettingsCommandError.invalidValue(key, "\(key) needs organization or repo")
            }
            githubRunnerScope = scope
        case "gitHub.privateKeyName":
            throw SettingsCommandError.refused(key, "\(key) is set when a private key is stored, not by settings set.")
        case "gitHub.organization":
            organization = raw.isEmpty ? nil : raw
        case "gitHub.owner":
            owner = raw.isEmpty ? nil : raw
        case "gitHub.repository":
            repository = raw.isEmpty ? nil : raw
        default:
            return false
        }
        return true
    }

    mutating func applyPool(_ key: String, _ raw: String, maxima: [RunnerPool: Int]) throws -> Bool {
        switch key {
        case "macOS.template":
            macOSTemplate = Self.template(raw)
        case "linux.template":
            linuxTemplate = Self.template(raw)
        case "macOS.count":
            macOSCount = try Self.bounded(raw, key: key, range: 0 ... (maxima[.macOS] ?? 2))
        case "linux.count":
            linuxCount = try Self.bounded(raw, key: key, range: 0 ... (maxima[.linux] ?? 0))
        case "macOS.runnerName":
            macOSRunnerName = raw
        case "linux.runnerName":
            linuxRunnerName = raw
        case "macOS.runnerLabels":
            macOSRunnerLabels = raw
        case "linux.runnerLabels":
            linuxRunnerLabels = raw
        case "macOS.runnerGroup":
            macOSRunnerGroup = raw
        case "linux.runnerGroup":
            linuxRunnerGroup = raw
        case "macOS.runnerDisableDefaultLabels":
            macOSDisableDefaultLabels = try Self.bool(raw, key: key)
        case "linux.runnerDisableDefaultLabels":
            linuxDisableDefaultLabels = try Self.bool(raw, key: key)
        case "macOS.runnerDisableUpdates":
            macOSDisableUpdates = try Self.bool(raw, key: key)
        case "linux.runnerDisableUpdates":
            linuxDisableUpdates = try Self.bool(raw, key: key)
        default:
            return false
        }
        return true
    }

    func write(_ key: String, to store: some SettingsStore, gitHub: GitHubCredentialsStore) {
        if key == "githubRunnerScope" {
            store.githubRunnerScope = githubRunnerScope
            return
        }
        if writeGeneral(key, to: store) || writeGitHub(key, gitHub: gitHub) || writePool(key, to: store) {
            return
        }
        if key.hasPrefix(Self.autotunePrefix) {
            store.autotune = autotune
            return
        }
    }

    private func lockPool(_ pool: RunnerPool, changedFrom before: Self, started: Bool) throws {
        guard started else {
            return
        }
        let prefix = pool.rawValue
        let names = [
            "template", "runnerName", "runnerLabels", "runnerGroup", "runnerDisableDefaultLabels", "runnerDisableUpdates"
        ]
        if let name = names.first(where: { values["\(prefix).\($0)"] != before.values["\(prefix).\($0)"] }) {
            let key = "\(prefix).\(name)"
            throw SettingsCommandError.refused(key, "\(key) cannot change while the \(prefix) pool is running.")
        }
    }

    private static let secretKeys: Set<String> = ["gitHub.appID", "gitHub.privateKey", "macOS.sshLogin", "linux.sshLogin"]

    private static func templateName(_ machine: SettingsDomain.VirtualMachine) -> String {
        machine.templateName ?? ""
    }

    private static func template(_ raw: String) -> SettingsDomain.VirtualMachine {
        raw.isEmpty || raw == "unknown" ? .unknown : .virtualMachine(raw)
    }

    private static func sshSecret(_ store: VirtualMachineSSHCredentialsStore?) -> Secret {
        Secret(isSet: !(store?.username ?? "").isEmpty && !(store?.password ?? "").isEmpty)
    }

    private static func folder(_ raw: String, key: String) throws -> String? {
        if raw.isEmpty {
            return nil
        }
        var isDirectory: ObjCBool = false
        guard raw.hasPrefix("/"), FileManager.default.fileExists(atPath: raw, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw SettingsCommandError.invalidValue(key, "\(key) needs an existing folder path, or an empty value to use Tart's default")
        }
        return raw
    }

    static func bool(_ raw: String, key: String) throws -> Bool {
        switch raw {
        case "true":
            true
        case "false":
            false
        default:
            throw SettingsCommandError.invalidValue(key, "\(key) needs true or false")
        }
    }

    static func bounded(_ raw: String, key: String, range: ClosedRange<Int>) throws -> Int {
        guard let value = Int(raw) else {
            throw SettingsCommandError.invalidValue(key, "\(key) needs a whole number")
        }
        guard range.contains(value) else {
            throw SettingsCommandError.invalidValue(key, "\(key) needs a whole number from \(range.lowerBound) to \(range.upperBound)")
        }
        return value
    }
}

private extension SettingsSnapshot {
    func writeGeneral(_ key: String, to store: some SettingsStore) -> Bool {
        switch key {
        case "applicationUIMode":
            store.applicationUIMode = applicationUIMode
        case "tartHome":
            store.tartHomeFolderURL = tartHome.map { URL(fileURLWithPath: $0, isDirectory: true) }
        case "startPoolsAtLaunch":
            store.startVirtualMachinesOnLaunch = startPoolsAtLaunch
        case "launchAtLogin":
            store.launchAtLogin = launchAtLogin
        case "keepAwake":
            store.keepAwake = keepAwake
        case "runnersServedElsewhere":
            store.runnersServedElsewhere = runnersServedElsewhere
        case "highestStartPressure":
            store.highestStartPressure = highestStartPressure
        case "cpuOvercommit":
            store.cpuOvercommit = cpuOvercommit
        case "control.readOnlyUsers":
            store.controlReadOnlyUsers = controlReadOnlyUsers
        case "analytics.hooks.repositories":
            store.analyticsHookRepositories = analyticsHookRepositories
        case "analytics.hooks.templates":
            store.analyticsHookTemplates = analyticsHookTemplates
        default:
            return false
        }
        return true
    }

    func writeGitHub(_ key: String, gitHub: GitHubCredentialsStore) -> Bool {
        switch key {
        case "gitHub.organization":
            gitHub.setOrganizationName(organization)
        case "gitHub.owner", "gitHub.repository":
            gitHub.setRepository(repository, withOwner: owner)
        default:
            return false
        }
        return true
    }

    func writePool(_ key: String, to store: some SettingsStore) -> Bool {
        switch key {
        case "macOS.template":
            store[pool: .macOS, \.virtualMachine] = macOSTemplate
        case "linux.template":
            store[pool: .linux, \.virtualMachine] = linuxTemplate
        case "macOS.count":
            store[pool: .macOS, \.numberOfVirtualMachines] = macOSCount
        case "linux.count":
            store[pool: .linux, \.numberOfVirtualMachines] = linuxCount
        case "macOS.runnerName":
            store[pool: .macOS, \.runnerName] = macOSRunnerName
        case "linux.runnerName":
            store[pool: .linux, \.runnerName] = linuxRunnerName
        case "macOS.runnerLabels":
            store[pool: .macOS, \.runnerLabels] = macOSRunnerLabels
        case "linux.runnerLabels":
            store[pool: .linux, \.runnerLabels] = linuxRunnerLabels
        case "macOS.runnerGroup":
            store[pool: .macOS, \.runnerGroup] = macOSRunnerGroup
        case "linux.runnerGroup":
            store[pool: .linux, \.runnerGroup] = linuxRunnerGroup
        case "macOS.runnerDisableDefaultLabels":
            store[pool: .macOS, \.runnerDisableDefaultLabels] = macOSDisableDefaultLabels
        case "linux.runnerDisableDefaultLabels":
            store[pool: .linux, \.runnerDisableDefaultLabels] = linuxDisableDefaultLabels
        case "macOS.runnerDisableUpdates":
            store[pool: .macOS, \.runnerDisableUpdates] = macOSDisableUpdates
        case "linux.runnerDisableUpdates":
            store[pool: .linux, \.runnerDisableUpdates] = linuxDisableUpdates
        default:
            return false
        }
        return true
    }
}
