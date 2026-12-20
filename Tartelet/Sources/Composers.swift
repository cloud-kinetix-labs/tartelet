import AppKit
import ControlData
import ControlDomain
import ControlProtocol
import FileSystemData
import Foundation
import GitHubData
import GitHubDomain
import HistoryData
import HistoryDomain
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
    /// Set before `controlService` is first used. The menu-bar app leaves the default.
    static var answeringProcess: AnsweringProcess = .menuBar

    static let settingsStore = AppStorageSettingsStore()

    static let hostSnapshots = TartHostSnapshotProvider(
        homeProvider: SettingsTartHomeProvider(settingsStore: settingsStore),
        shell: ProcessShell()
    )

    /// One admission for every pool, so both pools and their pending starts share one host budget.
    static let admission: HostCapacityAdmission = HostCapacityAdmission(
        snapshotProvider: hostSnapshots,
        limits: {
            CapacityLimits(
                highestStartPressure: settingsStore.highestStartPressure,
                cpuOvercommit: settingsStore.cpuOvercommit
            )
        },
        logger: logger(subsystem: "HostCapacityAdmission"),
        // History keeps the peaks of the snapshots admission reads anyway; nothing extra is measured.
        observeSnapshot: { snapshot in
            Task { @MainActor in
                jobHistory.recordResources(ResourceSample(snapshot, excluding: Set(manualMachines.directories)))
            }
        }
    )

    /// The Linux count is capped by the host's cores so a mistyped count cannot create unbounded start tasks;
    /// the admission still decides how many actually fit.
    static let maximumLinuxCount = ProcessInfo.processInfo.processorCount

    static let pools = VirtualMachinePools(
        macOS: fleet(for: .macOS),
        linux: fleet(for: .linux),
        customRunnerName: { settingsStore[pool: $0, \.runnerName] },
        // Pools start from the main thread (menu, settings, launch), where the manual list lives.
        protectedNames: { MainActor.assumeIsolated { manualMachines.protectedNamesInSelectedLibrary } }
    )

    /// Local job history. Lifecycle events are recorded as fleets run; GitHub jobs are read only
    /// when the History pane asks, with a token limited to reading Actions.
    @MainActor static let jobHistory = JobHistory(
        host: Host.current().localizedName ?? "This Mac",
        store: FileJobHistoryStore(
            fileURL: DiskFileSystem().applicationSupportDirectoryURL.appending(path: "History/job-history.json")
        ),
        client: NetworkingGitHubClient(
            credentialsStore: gitHubCredentialsStore,
            networkingService: URLSessionNetworkingService(logger: logger(subsystem: "JobHistory"))
        ),
        runnerScope: { settingsStore.githubRunnerScope },
        routing: {
            RunnerPool.allCases.map { pool in
                PoolRouting.configured(
                    pool: pool,
                    labels: settingsStore[pool: pool, \.runnerLabels],
                    disableDefaultLabels: settingsStore[pool: pool, \.runnerDisableDefaultLabels],
                    runnerName: settingsStore[pool: pool, \.runnerName],
                    templateName: settingsStore[pool: pool, \.virtualMachine].name
                )
            }
        }
    )

    /// Continuous resource samples, kept beside job history for 28 days.
    @MainActor static let resourceTelemetry = ResourceTelemetry(
        host: Host.current().localizedName ?? "This Mac",
        store: FileTelemetryStore(
            fileURL: DiskFileSystem().applicationSupportDirectoryURL.appending(path: "History/telemetry.json")
        )
    )

    /// Cache and selective-execution hook reports, kept beside job history for 28 days.
    @MainActor static let hookTelemetry = HookTelemetry(
        store: FileHookStore(
            fileURL: DiskFileSystem().applicationSupportDirectoryURL.appending(path: "History/hooks.json")
        )
    )

    static var hookInbox: URL {
        let home = settingsStore.tartHomeFolderURL
            ?? FileManager.default.homeDirectoryForCurrentUser.appending(component: ".tart")
        return HookInbox.directory(tartHome: home)
    }

    /// Stable identity of this Mac, kept beside job history so a rename does not look like a new host.
    static let hostID = FileHostIdentity.loadOrCreate(
        at: DiskFileSystem().applicationSupportDirectoryURL.appending(path: "History/host-id")
    )

    /// Snapshots imported from this Mac and the other Macs named in the local hosts file.
    @MainActor static let fleetRepository = FleetRepository(
        store: FileFleetStore(
            fileURL: DiskFileSystem().applicationSupportDirectoryURL.appending(path: "History/fleet.json")
        )
    )

    static let fleetSnapshotSource = SSHFleetSnapshotSource(
        hostsFile: {
            if let override = ProcessInfo.processInfo.environment["TARTELET_HOSTS_FILE"], !override.isEmpty {
                return URL(fileURLWithPath: override)
            }
            return FileManager.default.homeDirectoryForCurrentUser.appending(path: ".config/tartelet/hosts.json")
        }
    )

    @MainActor static let resourceSampler = HostResourceSampler(snapshots: hostSnapshots)

    @MainActor static let telemetryRecorder = TelemetryRecorder(
        telemetry: resourceTelemetry,
        history: jobHistory,
        sampler: resourceSampler,
        ingestHooks: {
            await controlService.ingestHookInbox()
        },
        flushHooks: {
            await hookTelemetry.flush()
        }
    ) {
        RunnerPool.allCases.flatMap { pool in
            Self.pools.fleet(pool).slotNamesInUse.sorted().map { (pool: pool, runner: $0) }
        }
    }

    /// Persistent VMs beside the pools. They share the admission, so a manual start and a runner start are counted once,
    /// and they need no GitHub setup. Only references are stored; removing one never touches the VM. VMs another tool
    /// runs are started and stopped only through the commands saved for them, in their own file.
    @MainActor static let manualMachines: ManualMachines = ManualMachines(
        host: TartManualMachineHost(shell: ProcessShell()),
        store: FileManualMachineStore(
            fileURL: DiskFileSystem().applicationSupportDirectoryURL.appending(path: "ManualMachines/machines.json")
        ),
        admission: admission,
        selectedLibrary: {
            (settingsStore.tartHomeFolderURL ?? FileManager.default.homeDirectoryForCurrentUser.appending(component: ".tart"))
                .path(percentEncoded: false)
        },
        reservedNames: {
            Set(RunnerPool.allCases.compactMap { pool -> String? in
                if case let .virtualMachine(name) = settingsStore[pool: pool, \.virtualMachine] {
                    return name
                }
                return nil
            })
        },
        launcherHost: ProcessLauncherHost(),
        launcherStore: FileLauncherMachineStore(
            fileURL: DiskFileSystem().applicationSupportDirectoryURL.appending(path: "ManualMachines/launchers.json")
        ),
        protectionStore: FileManualMachineProtectionStore(
            fileURL: DiskFileSystem().applicationSupportDirectoryURL.appending(path: "ManualMachines/protection.json")
        )
    )

    /// How the Mac's two macOS seats are split between an external runner pool and role VMs. The app keeps the plan in
    /// Slots/, carries it out on role VMs only, and the external pool reads the plan and reports back in the same folder.
    @MainActor static let slotController: SlotController = SlotController(
        store: FileSlotStore(directory: DiskFileSystem().applicationSupportDirectoryURL.appending(path: "Slots")),
        manualMachines: manualMachines,
        macOSGuests: {
            (try? await hostSnapshots.hostSnapshot())?.guests.macOSGuestCount
        },
        ownPoolSeats: {
            pools.fleet(.macOS).isStarted ? settingsStore[pool: .macOS, \.numberOfVirtualMachines] : 0
        },
        planSaved: {
            Task { @MainActor in await slotController.tick() }
        }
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

    /// Keeps the Mac from idle sleep while `keepAwake` is on and a pool or role VM is running.
    @MainActor static let keepAwake = KeepAwakeController(
        settings: settingsStore,
        pools: pools,
        manualMachines: manualMachines,
        slots: slotController
    )

    /// Remembers which pools the operator left started, and restores them with the slots plan at login.
    @MainActor static let loginRestore = LoginRestoreController(
        settings: settingsStore,
        pools: pools,
        poolStateFile: DiskFileSystem().applicationSupportDirectoryURL.appending(path: "PoolState/pool-state.json"),
        readCapacity: { try await admission.read(templates: $0) },
        sshCredentialsStores: virtualMachineSSHCredentialsStores.mapValues { $0 },
        gitHubCredentialsStore: gitHubCredentialsStore,
        slots: slotController
    )

    /// The agent command's socket. Every command runs through the objects the Settings window and menu bar use.
    @MainActor static let controlServer = ControlServer(
        socketPath: ControlSocket.resolvedPath(
            bundleIdentifier: Bundle.main.bundleIdentifier ?? ControlSocket.defaultBundleIdentifier
        ),
        logger: logger(subsystem: "ControlServer"),
        readOnlyAccess: { uid in
            ControlAccess.isGranted(uid, names: ControlAccess.savedNames())
        },
        sharesSocket: {
            !ControlAccess.names(in: ControlAccess.savedNames()).isEmpty
        },
        stream: { request, write in await controlService.stream(request, write: write) },
        handle: { request in await controlService.handle(request) }
    )

    @MainActor static let eventLog = EventLog(
        directory: DiskFileSystem().applicationSupportDirectoryURL.appending(path: "Events")
    )

    @MainActor static let auditLog = AuditLog(
        directory: DiskFileSystem().applicationSupportDirectoryURL.appending(path: "Audit")
    )

    @MainActor static let controlService = ControlService(
        app: ControlAppInfo(
            version: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "unknown",
            build: Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "unknown",
            pid: ProcessInfo.processInfo.processIdentifier
        ),
        settingsStore: settingsStore,
        pools: pools,
        manualMachines: manualMachines,
        jobHistory: jobHistory,
        telemetry: resourceTelemetry,
        hookTelemetry: hookTelemetry,
        hookInbox: { Self.hookInbox },
        fleet: fleetRepository,
        fleetSource: fleetSnapshotSource,
        hostID: hostID,
        readCapacity: { try await admission.read(templates: $0) },
        sshCredentialsStores: virtualMachineSSHCredentialsStores.mapValues { $0 },
        gitHubCredentialsStore: gitHubCredentialsStore,
        sshProbe: AppGuestSSHProbe(client: CitadelSSHClient(logger: logger(subsystem: "GuestSSH"))),
        sshConfig: SSHConfigFiles.production(applicationSupport: DiskFileSystem().applicationSupportDirectoryURL),
        slots: slotController,
        keepAwake: keepAwake,
        loginRestore: loginRestore,
        applyLaunchAtLogin: { try LaunchAtLoginInstaller.apply($0) },
        answeringProcess: answeringProcess,
        requestShutdown: {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                NSApp.terminate(nil)
            }
        },
        isEditorStarted: { editor.isStarted },
        eventLog: eventLog,
        auditLog: auditLog,
        logsDirectory: DiskFileSystem().applicationSupportDirectoryURL.appending(path: "Logs"),
        hooksDirectory: DiskFileSystem().applicationSupportDirectoryURL.appending(path: "Hooks"),
        autotuneDirectory: DiskFileSystem().applicationSupportDirectoryURL.appending(path: "Autotune")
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
                            ),
                            didLaunchRunner: { name in
                                Task { @MainActor in
                                    let template = settingsStore[pool: pool, \.virtualMachine].name
                                    jobHistory.record(VirtualMachineLifecycleEvent(kind: .runnerLaunched, slot: name, template: template), pool: pool)
                                }
                            }
                        )
                    ])
                )
            ),
            maximumNumberOfMachines: pool == .macOS ? 2 : maximumLinuxCount,
            recordLifecycle: { event in
                recordLifecycle(event, pool: pool)
                Task { @MainActor in
                    controlService.recordLifecycle(event, pool: pool)
                }
            }
        )
    }

    /// Fleets report on the main actor; anything else is hopped there, so recording never blocks a start.
    private static func recordLifecycle(_ event: VirtualMachineLifecycleEvent, pool: RunnerPool) {
        if Thread.isMainThread {
            MainActor.assumeIsolated {
                jobHistory.record(event, pool: pool)
            }
        } else {
            Task { @MainActor in
                jobHistory.record(event, pool: pool)
            }
        }
    }

    private static func keychain(logger: Logger) -> Keychain {
        Keychain(logger: logger, accessGroup: "566MC7D8D4.dk.shape.Tartelet")
    }
}
