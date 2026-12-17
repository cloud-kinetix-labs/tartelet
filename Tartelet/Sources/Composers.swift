import FileSystemData
import Foundation
import GitHubData
import GitHubDomain
import Keychain
import LoggingData
import LoggingDomain
import NetworkingData
import Observation
import SettingsData
import ShellData
import SSHData
import VirtualMachineData
import VirtualMachineDomain

enum Composers {
    static let settingsStore = AppStorageSettingsStore()

    /// One admission for every pool, so both pools and their pending starts share one host budget.
    static let admission = HostCapacityAdmission(
        snapshotProvider: TartHostSnapshotProvider(
            homeProvider: SettingsTartHomeProvider(settingsStore: settingsStore),
            shell: ProcessShell()
        ),
        logger: logger(subsystem: "HostCapacityAdmission")
    )

    /// The Linux count is capped by the host's cores so a mistyped count cannot create unbounded start tasks;
    /// the admission still decides how many actually fit.
    static let maximumLinuxCount = ProcessInfo.processInfo.processorCount

    static let pools = VirtualMachinePools(
        macOS: fleet(for: .macOS),
        linux: fleet(for: .linux),
        customRunnerName: { settingsStore[pool: $0, \.runnerName] }
    )

    static let editor = VirtualMachineEditor(
        logger: logger(subsystem: "VirtualMachineEditor"),
        virtualMachine: SettingsVirtualMachine(
            tart: Tart(
                homeProvider: SettingsTartHomeProvider(
                    settingsStore: settingsStore
                ),
                shell: ProcessShell()
            ),
            settingsStore: settingsStore
        )
    )

    static let gitHubCredentialsStore = KeychainGitHubCredentialsStore(
        keychain: keychain(
            logger: logger(subsystem: "GitHubCredentialsStore")
        ),
        serviceName: "Tartelet GitHub Account"
    )

    /// The macOS pool keeps the original Keychain service, so an upgrade or a downgrade finds its login.
    static let virtualMachineSSHCredentialsStores: [RunnerPool: KeychainVirtualMachineSSHCredentialsStore] = [
        .macOS: KeychainVirtualMachineSSHCredentialsStore(
            keychain: keychain(
                logger: logger(subsystem: "KeychainVirtualMachineSSHCredentialsStore")
            ),
            serviceName: "Tartelet Virtual Machine SSH Credentials"
        ),
        .linux: KeychainVirtualMachineSSHCredentialsStore(
            keychain: keychain(
                logger: logger(subsystem: "KeychainVirtualMachineSSHCredentialsStore")
            ),
            serviceName: "Tartelet Linux Virtual Machine SSH Credentials"
        )
    ]

    static func logger(subsystem: String) -> Logger {
        FileLogger(
            fileSystem: DiskFileSystem(),
            dateProvider: FoundationDateProvider(),
            subsystem: subsystem,
            daysOfRetention: 7
        )
    }
}

private extension Composers {
    private static func fleet(for pool: RunnerPool) -> VirtualMachineFleet {
        VirtualMachineFleet(
            logger: logger(subsystem: "VirtualMachineFleet.\(pool.rawValue)"),
            admission: admission,
            baseVirtualMachine: SSHConnectingVirtualMachine(
                logger: logger(subsystem: "SSHConnectingVirtualMachine"),
                virtualMachine: SettingsVirtualMachine(
                    tart: Tart(
                        homeProvider: SettingsTartHomeProvider(
                            settingsStore: settingsStore
                        ),
                        shell: ProcessShell()
                    ),
                    settingsStore: settingsStore,
                    pool: pool
                ),
                sshClient: VirtualMachineSSHClient(
                    logger: logger(subsystem: "VirtualMachineSSHClient"),
                    client: CitadelSSHClient(
                        logger: logger(subsystem: "CitadelSSHClient")
                    ),
                    ipAddressReader: RetryingVirtualMachineIPAddressReader(),
                    credentialsStore: virtualMachineSSHCredentialsStores[pool]!,
                    connectionHandler: CompositeVirtualMachineSSHConnectionHandler([
                        PostBootScriptSSHConnectionHandler(),
                        GitHubActionsRunnerSSHConnectionHandler(
                            logger: logger(subsystem: "GitHubActionsRunnerSSHConnectionHandler"),
                            client: NetworkingGitHubClient(
                                credentialsStore: gitHubCredentialsStore,
                                networkingService: URLSessionNetworkingService(
                                    logger: logger(subsystem: "URLSessionNetworkingService")
                                )
                            ),
                            credentialsStore: gitHubCredentialsStore,
                            configuration: SettingsGitHubActionsRunnerConfiguration(
                                settingsStore: settingsStore,
                                pool: pool
                            )
                        )
                    ])
                )
            ),
            maximumNumberOfMachines: pool == .macOS ? 2 : maximumLinuxCount
        )
    }

    private static func keychain(logger: Logger) -> Keychain {
        Keychain(logger: logger, accessGroup: "566MC7D8D4.dk.shape.Tartelet")
    }
}
