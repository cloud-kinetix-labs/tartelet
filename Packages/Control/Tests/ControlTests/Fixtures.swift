import ControlDomain
import ControlProtocol
import Foundation
import GitHubDomain
import HistoryDomain
import LoggingDomain
import SettingsData
import SettingsDomain
import VirtualMachineData
import VirtualMachineDomain
import VirtualMachineTestSupport
import XCTest

let gib: UInt64 = 1 << 30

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

    func load() async throws -> JobHistoryLedger? { nil }
    func save(_ ledger: JobHistoryLedger) async throws { saves += 1 }
}

/// Counts every GitHub call; reads must make none.
final class CountingHistoryClient: GitHubJobHistoryClient, @unchecked Sendable {
    private(set) var calls = 0

    func getHistoryAccessToken(runnerScope: GitHubRunnerScope) async throws -> GitHubAppAccessToken {
        calls += 1
        throw GitHubJobHistoryError.permissionNotGranted
    }

    func getRepositories(with token: GitHubAppAccessToken, runnerScope: GitHubRunnerScope, page: Int) async throws -> GitHubPage<String> {
        calls += 1
        return GitHubPage(items: [], totalCount: 0)
    }

    func getWorkflowRunIDs(with token: GitHubAppAccessToken, repository: String, createdSince: Date, page: Int) async throws -> GitHubPage<Int> {
        calls += 1
        return GitHubPage(items: [], totalCount: 0)
    }

    func getJobs(with token: GitHubAppAccessToken, repository: String, runID: Int, page: Int) async throws -> GitHubPage<GitHubWorkflowJob> {
        calls += 1
        return GitHubPage(items: [], totalCount: 0)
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
    let historyClient = CountingHistoryClient()
    let history: JobHistory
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
    /// Read once, when `slots` is first used.
    var slotRetryAfter: TimeInterval = 60
    /// Matches the Settings window: GitHub, Tart home and the macOS pool lock while the template editor runs.
    var editorStarted = false
    /// Called before each settings key is written; a throw restores the previous settings.
    var settingsWriteHook: ((Int) throws -> Void)?
    private(set) lazy var slots = SlotController(
        store: FileSlotStore(directory: slotsFolder), manualMachines: manualMachines,
        macOSGuests: { [weak self] in self?.macOSGuests() }, ownPoolSeats: { [weak self] in self?.ownPoolSeats ?? 0 },
        now: { [weak self] in self?.clock ?? .distantPast }, retryAfter: slotRetryAfter
    )
    private(set) lazy var keepAwake = KeepAwakeController(
        settings: settings, pools: pools, manualMachines: manualMachines, slots: slots
    )
    private(set) lazy var service = ControlService(
        app: app, settingsStore: settings, pools: pools, manualMachines: manualMachines, jobHistory: history,
        readCapacity: { [admission] in try await admission.read(templates: $0) },
        sshCredentialsStores: ssh, gitHubCredentialsStore: gitHub, sshProbe: sshProbe,
        sshConfig: SSHConfigFiles(generated: sshConfigGenerated, userConfig: userSSHConfig, backup: userSSHConfigBackup),
        slots: slots, keepAwake: keepAwake,
        isEditorStarted: { [unowned self] in self.editorStarted },
        beforeSettingsWrite: { [unowned self] index in try self.settingsWriteHook?(index) }
    )

    init() {
        defaults = UserDefaults(suiteName: suiteName)!
        settings = AppStorageSettingsStore(userDefaults: defaults)
        admission = HostCapacityAdmission(snapshotProvider: capacityHost, logger: SilentLogger())
        let settings = settings
        let runners = runners
        pools = VirtualMachinePools(
            macOS: VirtualMachineFleet(
                logger: SilentLogger(), admission: admission,
                baseVirtualMachine: StubRunnerVirtualMachine(
                    name: "mac-template", host: runners,
                    templateName: { settings[pool: .macOS, \.virtualMachine].selectedTemplateName }
                ),
                maximumNumberOfMachines: 2
            ),
            linux: VirtualMachineFleet(
                logger: SilentLogger(), admission: admission,
                baseVirtualMachine: StubRunnerVirtualMachine(
                    name: "linux-template", host: runners,
                    templateName: { settings[pool: .linux, \.virtualMachine].selectedTemplateName }
                ),
                maximumNumberOfMachines: 12
            ),
            customRunnerName: { _ in "" }
        )
        let library = selectedLibrary
        manualMachines = ManualMachines(
            host: host, store: manualStore, admission: manualAdmission,
            selectedLibrary: { library }, reservedNames: { [] },
            shutdownTimeout: .milliseconds(30), startTimeout: .milliseconds(30), pollInterval: .milliseconds(1),
            launcherHost: launcher, launcherStore: launcherStore, protectionStore: protectionStore,
            statusTimeout: .milliseconds(30)
        )
        history = JobHistory(
            host: "Example Mac", store: historyStore, client: historyClient,
            runnerScope: { .organization }, routing: { [] }
        )
    }

    deinit {
        runners.finishAll()
        UserDefaults().removePersistentDomain(forName: suiteName)
        try? FileManager.default.removeItem(at: slotsFolder)
        try? FileManager.default.removeItem(at: sshFolder)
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
