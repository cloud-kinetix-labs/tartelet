import ControlProtocol
import Foundation
import GitHubDomain
import HistoryDomain
import SettingsDomain
import VirtualMachineDomain

/// Runs each command through the objects the Settings window and the menu bar use, and answers in JSON.
/// Reads only: nothing here saves a setting, reserves capacity or starts a guest. `vm list` runs the same
/// discovery the Settings window runs, which can add running guests from other libraries to the saved list.
@MainActor
public final class ControlService<Store: SettingsStore> {
    private let app: ControlAppInfo
    private let settingsStore: Store
    private let pools: VirtualMachinePools
    private let manualMachines: ManualMachines
    private let jobHistory: JobHistory
    private let readCapacity: @Sendable ([RunnerPool: String]) async throws -> HostCapacityReading
    private let sshCredentialsStores: [RunnerPool: VirtualMachineSSHCredentialsStore]
    private let gitHubCredentialsStore: GitHubCredentialsStore

    public init(
        app: ControlAppInfo,
        settingsStore: Store,
        pools: VirtualMachinePools,
        manualMachines: ManualMachines,
        jobHistory: JobHistory,
        readCapacity: @escaping @Sendable ([RunnerPool: String]) async throws -> HostCapacityReading,
        sshCredentialsStores: [RunnerPool: VirtualMachineSSHCredentialsStore],
        gitHubCredentialsStore: GitHubCredentialsStore
    ) {
        self.app = app
        self.settingsStore = settingsStore
        self.pools = pools
        self.manualMachines = manualMachines
        self.jobHistory = jobHistory
        self.readCapacity = readCapacity
        self.sshCredentialsStores = sshCredentialsStores
        self.gitHubCredentialsStore = gitHubCredentialsStore
    }

    public func handle(_ request: ControlRequest) async -> Data {
        let command: ControlCommand
        let counts: [String: Int]
        do {
            (command, counts) = try ControlCommands.parse(request.argv)
        } catch let error as ControlUsageError {
            return ControlJSON.failure(.usage, code: "usage", message: error.message, app: app)
        } catch {
            return ControlJSON.failure(.internalError, code: "internal", message: error.localizedDescription, app: app)
        }
        switch command.words {
        case ["status"]:
            return reply(status())
        case ["capacity"]:
            return await capacity(counts)
        case ["vm", "list"]:
            await manualMachines.refresh()
            return reply(ManualMachinesProjection(manualMachines))
        case ["history"]:
            jobHistory.refreshReport()
            return reply(HistoryProjection(jobHistory))
        case ["version"]:
            return reply(Empty())
        case ["help"]:
            return reply(["text": ControlCommands.helpText(for: Array(request.argv.dropFirst()))])
        case ["schema"]:
            return reply(ControlCommands.Schema())
        default:
            return ControlJSON.failure(.usage, code: "usage", message: "\(command.name) is not answered by this app", app: app)
        }
    }

    /// The counts and templates the Settings estimate reads, so both can be checked against one maximum.
    public var maximumCounts: [RunnerPool: Int] {
        Dictionary(uniqueKeysWithValues: RunnerPool.allCases.map { ($0, pools.fleet($0).maximumNumberOfMachines) })
    }
}

private extension ControlService {
    func reply(_ result: some Encodable) -> Data {
        ControlJSON.line(ControlReply(app: app, result: result))
    }

    func status() -> StatusProjection {
        StatusProjection(
            tartHome: settingsStore.tartHomeFolderURL?.path(percentEncoded: false),
            selectedLibrary: manualMachines.selectedLibrary(),
            startPoolsAtLaunch: settingsStore.startVirtualMachinesOnLaunch,
            pools: Dictionary(uniqueKeysWithValues: RunnerPool.allCases.map { pool in
                let fleet = pools.fleet(pool)
                let sshCredentials = sshCredentialsStores[pool]
                let configuration = sshCredentials.map { credentials in
                    ConfigurationState(
                        pool: pool, settingsStore: settingsStore,
                        virtualMachineSSHCredentialsStore: credentials, githubCredentialsStore: gitHubCredentialsStore
                    )
                }
                return (pool.rawValue, StatusProjection.Pool(
                    template: settingsStore[pool: pool, \.virtualMachine].templateName,
                    count: settingsStore[pool: pool, \.numberOfVirtualMachines],
                    maximum: fleet.maximumNumberOfMachines,
                    started: fleet.isStarted,
                    stopping: fleet.isStopping,
                    heldStarts: fleet.heldStarts.mapValues { $0.map(\.description) },
                    startRefusal: pools.startRefusals[pool],
                    configuration: configuration.map(\.code) ?? "unknown",
                    instruction: configuration?.shortInstruction,
                    sshLogin: sshCredentials.map { Secret(isSet: !($0.username ?? "").isEmpty && !($0.password ?? "").isEmpty) } ?? .unset,
                    runner: StatusProjection.Runner(
                        name: settingsStore[pool: pool, \.runnerName],
                        labels: settingsStore[pool: pool, \.runnerLabels],
                        group: settingsStore[pool: pool, \.runnerGroup],
                        disableDefaultLabels: settingsStore[pool: pool, \.runnerDisableDefaultLabels],
                        disableUpdates: settingsStore[pool: pool, \.runnerDisableUpdates]
                    )
                ))
            }),
            gitHub: StatusProjection.GitHub(
                scope: settingsStore.githubRunnerScope.rawValue,
                organization: gitHubCredentialsStore.organizationName,
                owner: gitHubCredentialsStore.ownerName,
                repository: gitHubCredentialsStore.repositoryName,
                appID: Secret(isSet: !(gitHubCredentialsStore.appId ?? "").isEmpty),
                privateKey: Secret(isSet: gitHubCredentialsStore.privateKey != nil)
            )
        )
    }

    func capacity(_ flags: [String: Int]) async -> Data {
        var counts: [RunnerPool: Int] = [:]
        var templates: [RunnerPool: String] = [:]
        for pool in RunnerPool.allCases {
            let given = flags["--\(pool.rawValue.lowercased())"]
            if let given, let maximum = maximumCounts[pool], given > maximum {
                return ControlJSON.failure(.usage, code: "usage", message: "\(pool.title) allows at most \(maximum) virtual machines", app: app)
            }
            counts[pool] = given ?? settingsStore[pool: pool, \.numberOfVirtualMachines]
            templates[pool] = settingsStore[pool: pool, \.virtualMachine].templateName
        }
        do {
            let reading = try await readCapacity(templates)
            let estimate = CapacityEstimate(reading: reading, counts: counts, maximumCounts: maximumCounts)
            return reply(CapacityProjection(estimate, templates: templates, isWhatIf: !flags.isEmpty))
        } catch {
            return ControlJSON.failure(.refused, code: "unavailable", message: error.localizedDescription, app: app)
        }
    }
}

extension SettingsDomain.VirtualMachine {
    var templateName: String? {
        if case let .virtualMachine(name) = self {
            return name
        }
        return nil
    }
}

extension ConfigurationState {
    var code: String {
        switch self {
        case .ready:
            "ready"
        case .missingVirtualMachine:
            "missingVirtualMachine"
        case .missingSSHCredentials:
            "missingSSHCredentials"
        case .missingGitHubAppId:
            "missingGitHubAppID"
        case .missingGitHubPrivateKey:
            "missingGitHubPrivateKey"
        case .missingGitHubOrganizationName:
            "missingGitHubOrganizationName"
        case .missingGitHubOwnerName:
            "missingGitHubOwnerName"
        case .missingGitHubRepositoryName:
            "missingGitHubRepositoryName"
        }
    }
}
