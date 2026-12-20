import ControlDomain
import ControlProtocol
import Foundation
import GitHubDomain
import HistoryData
import HistoryDomain
import LoggingDomain
import SettingsData
import SettingsDomain
import VirtualMachineData
import VirtualMachineDomain
import VirtualMachineTestSupport
import XCTest

let gib: UInt64 = 1 << 30

/// A fleet store in memory whose loads and saves can be made to fail.
final class FlakyFleetStore: FleetStore, @unchecked Sendable {
    var ledger: FleetLedger?
    var loadFails = false
    var saveFails = false

    func load() async throws -> FleetLedger? {
        if loadFails {
            throw CocoaError(.fileReadNoPermission)
        }
        return ledger
    }

    func save(_ ledger: FleetLedger) async throws {
        if saveFails {
            throw CocoaError(.fileWriteNoPermission)
        }
        self.ledger = ledger
    }
}

final class URLBox: @unchecked Sendable {
    var url: URL
    init(_ url: URL) { self.url = url }
}

final class PathBox: @unchecked Sendable {
    var path: String
    init(_ path: String) { self.path = path }
}

struct SilentLogger: Logger {
    func info(_ message: String) {}
    func error(_ message: String) {}
}

/// Records every log line the control server writes.
final class CapturingLogger: Logger, @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []

    var text: String {
        lock.withLock { lines.joined(separator: "\n") }
    }

    func info(_ message: String) {
        lock.withLock { lines.append(message) }
    }

    func error(_ message: String) {
        lock.withLock { lines.append(message) }
    }
}

/// An 18-core, 36 GiB host with roomy drives, a 3-core Mac template and a 2-core Linux template.
struct FixedHost: HostSnapshotProvider {
    var specs = ["mac-template": GuestSpec(os: .macOS, cpuCount: 3, memoryBytes: 4 * gib), "linux-template": GuestSpec(os: .linux, cpuCount: 2, memoryBytes: 4 * gib)]

    func snapshot(template: String) async throws -> StartSnapshot {
        StartSnapshot(host: try await hostSnapshot(), template: try await guestSpec(template: template))
    }

    func hostSnapshot() async throws -> HostSnapshot {
        let roomy = StorageLocation(volume: "disk9s1", container: "disk9", containerFreeBytes: 4_000 * gib, volumeAvailableBytes: 4_000 * gib)
        return HostSnapshot(
            physicalCPUCount: 18, physicalMemoryBytes: 36 * gib, memoryPressure: .normal, guests: .known([]),
            storage: [.virtualMachines: roomy, .cache: roomy, .startup: roomy], managedVirtualMachinesDirectory: "/example/vms", swapUsedBytes: gib
        )
    }

    func guestSpec(template: String) async throws -> GuestSpec {
        guard let spec = specs[template] else {
            throw ManualMachineError.unavailable("Tart has no \(template)")
        }
        return spec
    }
}

final class MemorySSHCredentials: VirtualMachineSSHCredentialsStore {
    var username: String?
    var password: String?
    /// When true, writes leave the store unchanged, as a Keychain failure would.
    var failWrites = false
    init(username: String? = nil, password: String? = nil) {
        self.username = username
        self.password = password
    }

    func setUsername(_ username: String?) {
        if !failWrites { self.username = username }
    }

    func setPassword(_ password: String?) {
        if !failWrites { self.password = password }
    }
}

final class MemoryGitHubCredentials: GitHubCredentialsStore {
    var organizationName: String?
    var repositoryName: String?
    var ownerName: String?
    var appId: String?
    var privateKey: Data?
    /// When true, writes leave the store unchanged, as a Keychain failure would.
    var failWrites = false

    func setOrganizationName(_ organizationName: String?) { self.organizationName = organizationName }
    func setRepository(_ repositoryName: String?, withOwner ownerName: String?) {
        self.repositoryName = repositoryName
        self.ownerName = ownerName
    }
    func setAppID(_ appID: String?) {
        if !failWrites { appId = appID }
    }
    func setPrivateKey(_ privateKeyData: Data?) {
        if !failWrites { privateKey = privateKeyData }
    }
}

final class MemoryHistoryStore: JobHistoryStore, @unchecked Sendable {
    private(set) var saves = 0
    /// Nil until a test seeds a ledger or history saves one.
    var ledger: JobHistoryLedger?

    func load() async throws -> JobHistoryLedger? { ledger }
    func save(_ ledger: JobHistoryLedger) async throws {
        saves += 1
        self.ledger = ledger
    }
}

final class MemoryTelemetryStore: TelemetryStore, @unchecked Sendable {
    var ledger: TelemetryLedger?

    func load() async throws -> TelemetryLedger? { ledger }
    func save(_ ledger: TelemetryLedger) async throws {
        self.ledger = ledger
    }
}

final class MemoryHookStore: HookTelemetryStore, @unchecked Sendable {
    var ledger: HookTelemetryLedger?

    func load() async throws -> HookTelemetryLedger? { ledger }
    func save(_ ledger: HookTelemetryLedger) async throws {
        self.ledger = ledger
    }
}

/// Deterministic host and VM readings for the harness. Missing metrics stay nil.
final class FakeResourceSampler: ResourceSampler, @unchecked Sendable {
    var host = HostResourceReading(
        utilizationPercent: 40, idlePercent: 60, cpuPercent: 40, memoryUsedBytes: 8 * gib, swapUsedBytes: gib,
        diskReadBytes: 100, diskWriteBytes: 200, networkRxBytes: 300, networkTxBytes: 400
    )
    var vm = VMResourceReading(
        cpuPercent: 25, memoryUsedBytes: 1 * gib, swapUsedBytes: 0, diskReadBytes: 10, diskWriteBytes: 20,
        networkRxBytes: 30, networkTxBytes: 40, vcpus: 3, memoryBytes: 4 * gib
    )

    func readHost() async -> HostResourceReading { host }

    func readVM(runner: String, pool: RunnerPool) async -> VMResourceReading {
        _ = runner
        _ = pool
        return vm
    }
}

/// Counts every GitHub call; reads must make none. Import tests replace the token error and jobs.
final class CountingHistoryClient: GitHubJobHistoryClient, @unchecked Sendable {
    private(set) var calls = 0
    var tokenError: Error? = GitHubJobHistoryError.permissionNotGranted
    var unreachable = false
    var delayNanoseconds: UInt64 = 0
    var repositories = ["example-org/app"]
    var jobs: [GitHubWorkflowJob] = []
    var artifacts: [Int: [GitHubRunArtifact]] = [:]
    var artifactZips: [Int: Data] = [:]

    func getHistoryAccessToken(runnerScope: GitHubRunnerScope) async throws -> GitHubAppAccessToken {
        calls += 1
        if delayNanoseconds > 0 {
            try await Task.sleep(nanoseconds: delayNanoseconds)
        }
        if unreachable {
            throw URLError(.notConnectedToInternet)
        }
        if let tokenError {
            throw tokenError
        }
        return GitHubAppAccessToken("history")
    }

    func getRepositories(with token: GitHubAppAccessToken, runnerScope: GitHubRunnerScope, page: Int) async throws -> GitHubPage<String> {
        calls += 1
        return GitHubPage(items: page == 1 ? repositories : [], totalCount: repositories.count)
    }

    func getWorkflowRunIDs(with token: GitHubAppAccessToken, repository: String, createdSince: Date, page: Int) async throws -> GitHubPage<Int> {
        calls += 1
        let ids = Array(Set(jobs.map(\.runID))).sorted()
        return GitHubPage(items: page == 1 ? ids : [], totalCount: ids.count)
    }

    func getJobs(with token: GitHubAppAccessToken, repository: String, runID: Int, page: Int) async throws -> GitHubPage<GitHubWorkflowJob> {
        calls += 1
        let items = jobs.filter { $0.runID == runID }
        return GitHubPage(items: page == 1 ? items : [], totalCount: items.count)
    }

    func getRunArtifacts(
        with token: GitHubAppAccessToken, repository: String, runID: Int, page: Int
    ) async throws -> GitHubPage<GitHubRunArtifact> {
        calls += 1
        let items = artifacts[runID] ?? []
        return GitHubPage(items: page == 1 ? items : [], totalCount: items.count)
    }

    func downloadArtifact(with token: GitHubAppAccessToken, repository: String, artifactID: Int) async throws -> Data {
        calls += 1
        return artifactZips[artifactID] ?? Data()
    }
}

final class LifecycleSink: @unchecked Sendable {
    var handler: (VirtualMachineLifecycleEvent, RunnerPool) -> Void = { _, _ in }

    func record(_ event: VirtualMachineLifecycleEvent, pool: RunnerPool) {
        if Thread.isMainThread {
            handler(event, pool)
        } else {
            DispatchQueue.main.async { self.handler(event, pool) }
        }
    }
}

/// cfprefsd can rewrite an empty suite after a world deletes its preference file. Re-delete on a delay and at exit.
enum TestPreferenceJanitor {
    private static let lock = NSLock()
    private static var suites: [String] = []
    private static var listURL: URL?
    private static let started: Bool = {
        atexit {
            TestPreferenceJanitor.sweep()
        }
        return true
    }()

    static func remember(_ suite: String) {
        _ = started
        lock.lock()
        suites.append(suite)
        startSweeperIfNeeded()
        if let listURL, let handle = try? FileHandle(forWritingTo: listURL) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: Data((suite + "\n").utf8))
        }
        lock.unlock()
    }

    /// cfprefsd can rewrite the suite after this process exits, so a child deletes the files once the process is gone.
    private static func startSweeperIfNeeded() {
        guard listURL == nil else {
            return
        }
        let list = FileManager.default.temporaryDirectory
            .appending(path: "ControlTests-suites-\(ProcessInfo.processInfo.processIdentifier).txt")
        FileManager.default.createFile(atPath: list.path, contents: Data())
        listURL = list
        let parent = ProcessInfo.processInfo.processIdentifier
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = [
            "-c",
            """
            parent=\(parent)
            while kill -0 "$parent" 2>/dev/null; do sleep 0.2; done
            sweep() {
              while IFS= read -r suite; do
                [ -n "$suite" ] || continue
                rm -f "$HOME/Library/Preferences/$suite.plist"
              done < '\(list.path)'
            }
            # cfprefsd has rewritten a suite about 6s after the test process exited.
            sleep 2
            sweep
            sleep 3
            sweep
            sleep 5
            sweep
            sleep 5
            sweep
            rm -f '\(list.path)'
            """
        ]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try? process.run()
    }

    static func remove(_ suite: String) {
        UserDefaults.standard.removePersistentDomain(forName: suite)
        CFPreferencesAppSynchronize(suite as CFString)
        try? FileManager.default.removeItem(
            at: FileManager.default.homeDirectoryForCurrentUser
                .appending(path: "Library/Preferences/\(suite).plist")
        )
    }

    static func removeSoon(_ suite: String) {
        remove(suite)
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.4) { remove(suite) }
        DispatchQueue.global().asyncAfter(deadline: .now() + 1.5) { remove(suite) }
    }

    static func sweep() {
        lock.lock()
        let all = suites
        lock.unlock()
        for suite in all {
            remove(suite)
        }
    }
}

/// The app's objects wired as `Composers` wires them, over in-memory stores and a fixed host.
@MainActor
final class World {
    let suiteName = "ControlTests.\(UUID().uuidString)"
    let defaults: UserDefaults
    let settings: AppStorageSettingsStore
    let capacityHost = ControlTestHost()
    let admission: HostCapacityAdmission
    let runners = StubRunnerHost()
    let pools: VirtualMachinePools
    let host = FakeManualHost()
    let manualStore = FakeManualStore()
    let manualAdmission = FakeManualAdmission()
    let launcher = FakeLauncherHost()
    let launcherStore = FakeLauncherStore()
    let protectionStore = FakeProtectionStore()
    let manualMachines: ManualMachines
    let historyStore = MemoryHistoryStore()
    let telemetryStore = MemoryTelemetryStore()
    let hookStore = MemoryHookStore()
    let historyClient = CountingHistoryClient()
    let history: JobHistory
    let telemetry: ResourceTelemetry
    let hooks: HookTelemetry
    let hookInbox: URL
    let fleetStore = FlakyFleetStore()
    let fleet: FleetRepository
    let fleetSource: SSHFleetSnapshotSource
    var fleetHostsURL: URL {
        get { fleetHostsBox.url }
        set { fleetHostsBox.url = newValue }
    }
    var fleetSSHExecutable: String {
        get { fleetSSHBox.path }
        set { fleetSSHBox.path = newValue }
    }
    private let fleetHostsBox: URLBox
    private let createdHostsFile: URL
    private let fleetSSHBox: PathBox
    let sampler = FakeResourceSampler()
    let historyDirectory: URL?
    let hostName: String
    let hostID: String
    var telemetryInterval: TimeInterval = 0.05
    let opsFolder: URL
    let logsFolder: URL
    let eventLog: EventLog
    let auditLog: AuditLog
    var eventRetention = ControlCommands.eventRetention
    var auditRetention = ControlCommands.auditRetention
    let lifecycleSink: LifecycleSink
    let ownsOpsFolder: Bool
    let ssh = [RunnerPool.macOS: MemorySSHCredentials(), .linux: MemorySSHCredentials()]
    let sshProbe = FakeGuestSSHProbe()
    let gitHub = MemoryGitHubCredentials()
    let app = ControlAppInfo(version: "9.9.9", build: "42", pid: 42)
    let selectedLibrary = "/Users/runner/.tart"
    /// The Slots folder, a temporary one per world.
    let slotsFolder = FileManager.default.temporaryDirectory.appending(path: "ControlTests-slots-\(UUID().uuidString)")
    /// Temporary SSH configuration files, so tests never touch the real `~/.ssh`.
    let sshFolder = FileManager.default.temporaryDirectory.appending(path: "ControlTests-ssh-\(UUID().uuidString)")
    var sshConfigGenerated: URL { sshFolder.appending(path: "ssh_config") }
    var userSSHConfig: URL { sshFolder.appending(path: "ssh_user_config") }
    var userSSHConfigBackup: URL { sshFolder.appending(path: "ssh_user_config.tartelet-backup") }
    /// What the host says about its macOS guests, and the seats Tartelet's own macOS pool takes.
    var macOSGuests: @MainActor () -> Int? = { 0 }
    var ownPoolSeats = 0
    var clock = Date(timeIntervalSince1970: 1_800_000_000)
    /// Added to the real time the control service reads, so a test can move past a cooldown or holdout.
    var serviceClockOffset: TimeInterval = 0
    /// Read once, when `slots` is first used.
    var slotRetryAfter: TimeInterval = 60
    /// Matches the Settings window: GitHub, Tart home and the macOS pool lock while the template editor runs.
    var editorStarted = false
    /// Called before each settings key is written; a throw restores the previous settings.
    var settingsWriteHook: ((Int) throws -> Void)?
    private(set) lazy var slots: SlotController = {
        let controller = SlotController(
            store: FileSlotStore(directory: slotsFolder), manualMachines: manualMachines,
            macOSGuests: { [weak self] in self?.macOSGuests() },
            ownPoolSeats: { [weak self] in
                guard let self else {
                    return 0
                }
                let started = self.pools.fleet(.macOS).isStarted
                    ? self.settings[pool: .macOS, \.numberOfVirtualMachines] : 0
                return max(self.ownPoolSeats, started)
            },
            now: { [weak self] in self?.clock ?? .distantPast }, retryAfter: slotRetryAfter
        )
        controller.onRestart = { [weak self] attempt in
            self?.service.emit("slotsRoleRestart", data: [
                "name": attempt.name,
                "attempt": String(attempt.attempt),
                "limit": String(attempt.limit),
                "outcome": attempt.outcome
            ])
        }
        return controller
    }()
    private(set) lazy var keepAwake = KeepAwakeController(
        settings: settings, pools: pools, manualMachines: manualMachines, slots: slots
    )
    private(set) lazy var loginRestore = LoginRestoreController(
        settings: settings, pools: pools, poolStateFile: opsFolder.appending(path: "pool-state.json"),
        readCapacity: { [admission] in try await admission.read(templates: $0) },
        sshCredentialsStores: ssh, gitHubCredentialsStore: gitHub, slots: slots
    )
    private(set) lazy var service = ControlService(
        app: app, settingsStore: settings, pools: pools, manualMachines: manualMachines, jobHistory: history,
        telemetry: telemetry,
        hookTelemetry: hooks,
        hookInbox: { [unowned self] in self.hookInbox },
        fleet: fleet,
        fleetSource: fleetSource,
        hostID: hostID,
        readCapacity: { [admission] in try await admission.read(templates: $0) },
        sshCredentialsStores: ssh, gitHubCredentialsStore: gitHub, sshProbe: sshProbe,
        sshConfig: SSHConfigFiles(generated: sshConfigGenerated, userConfig: userSSHConfig, backup: userSSHConfigBackup),
        slots: slots, keepAwake: keepAwake,
        loginRestore: loginRestore,
        isEditorStarted: { [unowned self] in self.editorStarted },
        beforeSettingsWrite: { [unowned self] index in try self.settingsWriteHook?(index) },
        eventLog: eventLog,
        auditLog: auditLog,
        logsDirectory: logsFolder,
        hooksDirectory: self.opsFolder.appending(path: "Hooks"),
        autotuneDirectory: self.opsFolder.appending(path: "Autotune"),
        now: { [unowned self] in Date().addingTimeInterval(self.serviceClockOffset) }
    )

    init(
        opsFolder: URL? = nil, eventRetention: Int = ControlCommands.eventRetention,
        auditRetention: Int = ControlCommands.auditRetention, historyDirectory: URL? = nil,
        hostName: String = "Example Mac",
        hostID: String = UUID().uuidString
    ) {
        defaults = UserDefaults(suiteName: suiteName)!
        TestPreferenceJanitor.remember(suiteName)
        settings = AppStorageSettingsStore(userDefaults: defaults)
        admission = HostCapacityAdmission(snapshotProvider: capacityHost, logger: SilentLogger())
        ownsOpsFolder = opsFolder == nil
        self.historyDirectory = historyDirectory
        self.hostName = hostName
        self.hostID = hostID
        let hostsFile = FileManager.default.temporaryDirectory.appending(path: "ControlTests-hosts-\(UUID().uuidString).json")
        try? Data(#"{"hosts":{}}"#.utf8).write(to: hostsFile)
        fleetHostsBox = URLBox(hostsFile)
        createdHostsFile = hostsFile
        fleetSSHBox = PathBox("/usr/bin/ssh")
        self.opsFolder = opsFolder ?? FileManager.default.temporaryDirectory.appending(path: "ControlTests-ops-\(UUID().uuidString)")
        logsFolder = self.opsFolder.appending(path: "Logs")
        self.eventRetention = eventRetention
        self.auditRetention = auditRetention
        eventLog = EventLog(directory: self.opsFolder.appending(path: "Events"), retention: eventRetention)
        auditLog = AuditLog(directory: self.opsFolder.appending(path: "Audit"), retention: auditRetention)
        try? FileManager.default.createDirectory(at: logsFolder, withIntermediateDirectories: true)
        let settings = settings
        let runners = runners
        let sink = LifecycleSink()
        pools = VirtualMachinePools(
            macOS: VirtualMachineFleet(
                logger: SilentLogger(), admission: admission,
                baseVirtualMachine: StubRunnerVirtualMachine(
                    name: "mac-template", host: runners,
                    templateName: { settings[pool: .macOS, \.virtualMachine].selectedTemplateName }
                ),
                maximumNumberOfMachines: 2,
                recordLifecycle: { event in sink.record(event, pool: .macOS) }
            ),
            linux: VirtualMachineFleet(
                logger: SilentLogger(), admission: admission,
                baseVirtualMachine: StubRunnerVirtualMachine(
                    name: "linux-template", host: runners,
                    templateName: { settings[pool: .linux, \.virtualMachine].selectedTemplateName }
                ),
                maximumNumberOfMachines: 12,
                recordLifecycle: { event in sink.record(event, pool: .linux) }
            ),
            customRunnerName: { _ in "" }
        )
        lifecycleSink = sink
        let library = selectedLibrary
        manualMachines = ManualMachines(
            host: host, store: manualStore, admission: manualAdmission,
            selectedLibrary: { library }, reservedNames: { [] },
            shutdownTimeout: .milliseconds(30), startTimeout: .milliseconds(30), pollInterval: .milliseconds(1),
            launcherHost: launcher, launcherStore: launcherStore, protectionStore: protectionStore,
            statusTimeout: .milliseconds(30), launcherSettle: .milliseconds(10)
        )
        let settingsForRouting = settings
        let historyBacking: JobHistoryStore = historyDirectory.map { directory in
            FileJobHistoryStore(fileURL: directory.appending(path: "job-history.json"))
        } ?? historyStore
        let telemetryBacking: TelemetryStore = historyDirectory.map { directory in
            FileTelemetryStore(fileURL: directory.appending(path: "telemetry.json"))
        } ?? telemetryStore
        let hookBacking: HookTelemetryStore = historyDirectory.map { directory in
            FileHookStore(fileURL: directory.appending(path: "hooks.json"))
        } ?? hookStore
        hookInbox = (historyDirectory ?? self.opsFolder).appending(path: "tartelet-hooks")
        try? FileManager.default.createDirectory(at: hookInbox, withIntermediateDirectories: true)
        history = JobHistory(
            host: hostName, store: historyBacking, client: historyClient,
            runnerScope: { .organization },
            routing: {
                RunnerPool.allCases.map { pool in
                    PoolRouting.configured(
                        pool: pool,
                        labels: settingsForRouting[pool: pool, \.runnerLabels],
                        disableDefaultLabels: settingsForRouting[pool: pool, \.runnerDisableDefaultLabels],
                        runnerName: settingsForRouting[pool: pool, \.runnerName],
                        templateName: settingsForRouting[pool: pool, \.virtualMachine].name
                    )
                }
            }
        )
        telemetry = ResourceTelemetry(host: hostName, store: telemetryBacking)
        hooks = HookTelemetry(store: hookBacking)
        let fleetBacking: FleetStore = historyDirectory.map { directory in
            FileFleetStore(fileURL: directory.appending(path: "fleet.json"))
        } ?? fleetStore
        fleet = FleetRepository(store: fleetBacking)
        let hostsBox = fleetHostsBox
        let sshBox = fleetSSHBox
        fleetSource = SSHFleetSnapshotSource(
            hostsFile: { hostsBox.url },
            sshExecutable: { sshBox.path },
            tarteletCommand: ProcessInfo.processInfo.environment["TARTELET_CLI"] ?? "tartelet"
        )
        lifecycleSink.handler = { [weak self] event, pool in
            self?.history.record(event, pool: pool)
            self?.service.recordLifecycle(event, pool: pool)
        }
    }

    private(set) lazy var telemetryRecorder = TelemetryRecorder(
        telemetry: telemetry,
        history: history,
        sampler: sampler,
        interval: telemetryInterval,
        ingestHooks: { [weak self] in
            await self?.service.ingestHookInbox()
        },
        flushHooks: { [weak self] in
            await self?.hooks.flush()
        },
        runningRunners: { [weak self] in
            guard let self else {
                return []
            }
            return RunnerPool.allCases.flatMap { pool in
                self.pools.fleet(pool).slotNamesInUse.sorted().map { (pool: pool, runner: $0) }
            }
        }
    )

    func ageFleetSnapshots(by interval: TimeInterval) async {
        await fleet.ageSnapshots(by: interval)
    }

    func startTelemetry() {
        telemetryRecorder.start()
    }

    func stopTelemetry() {
        telemetryRecorder.stop()
    }

    func stopTelemetryAndFlush() async {
        await telemetryRecorder.stopAndFlush()
    }

    deinit {
        runners.finishAll()
        defaults.removePersistentDomain(forName: suiteName)
        defaults.synchronize()
        try? FileManager.default.removeItem(at: slotsFolder)
        try? FileManager.default.removeItem(at: sshFolder)
        try? FileManager.default.removeItem(at: createdHostsFile)
        if fleetHostsBox.url != createdHostsFile {
            try? FileManager.default.removeItem(at: fleetHostsBox.url)
        }
        TestPreferenceJanitor.removeSoon(suiteName)
        if ownsOpsFolder {
            try? FileManager.default.removeItem(at: opsFolder)
            let folder = opsFolder
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.4) {
                try? FileManager.default.removeItem(at: folder)
            }
        }
    }

    func result(_ argv: String...) async throws -> [String: Any] {
        let reply = try await run(argv)
        return try XCTUnwrap(reply["result"] as? [String: Any], "\(reply)")
    }

    func run(_ argv: String...) async throws -> [String: Any] {
        try await run(argv)
    }

    func run(_ argv: [String]) async throws -> [String: Any] {
        let data = await service.handle(ControlRequest(argv: argv))
        XCTAssertEqual(data.last, UInt8(ascii: "\n"), "one line per reply")
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }
}
