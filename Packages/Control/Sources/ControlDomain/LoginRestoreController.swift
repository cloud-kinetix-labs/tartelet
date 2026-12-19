import Foundation
import GitHubDomain
import SettingsDomain
import VirtualMachineDomain

/// One start a login restore could not carry out, with the same reasons a normal start would name.
public struct RestoreBlock: Equatable, Sendable {
    public var target: String
    public var reasons: [String]

    public init(target: String, reasons: [String]) {
        self.target = target
        self.reasons = reasons
    }
}

/// Restores runner pools and carries out the saved slots plan when the daemon starts at login.
@MainActor
public final class LoginRestoreController<Store: SettingsStore> {
    public private(set) var restoredPools = false
    public private(set) var restoredPlan = false
    public private(set) var restoreBlocked: [RestoreBlock] = []

    private let settings: Store
    private let pools: VirtualMachinePools
    private let poolState: FilePoolStateStore
    private let readCapacity: @Sendable ([RunnerPool: String]) async throws -> HostCapacityReading
    private let sshCredentialsStores: [RunnerPool: VirtualMachineSSHCredentialsStore]
    private let gitHubCredentialsStore: GitHubCredentialsStore
    private let slots: SlotController?
    private var frozen = false
    private var intent: PoolIntent

    public init(
        settings: Store,
        pools: VirtualMachinePools,
        poolStateFile: URL?,
        readCapacity: @escaping @Sendable ([RunnerPool: String]) async throws -> HostCapacityReading,
        sshCredentialsStores: [RunnerPool: VirtualMachineSSHCredentialsStore],
        gitHubCredentialsStore: GitHubCredentialsStore,
        slots: SlotController?
    ) {
        self.settings = settings
        self.pools = pools
        poolState = FilePoolStateStore(fileURL: poolStateFile)
        self.readCapacity = readCapacity
        self.sshCredentialsStores = sshCredentialsStores
        self.gitHubCredentialsStore = gitHubCredentialsStore
        self.slots = slots
        intent = poolState.load()
    }

    /// A new process run. `restoredPools` and `restoredPlan` stay false until `restore()` finishes.
    public func beginRun() {
        restoredPools = false
        restoredPlan = false
        restoreBlocked = []
        frozen = false
        intent = poolState.load()
    }

    /// Starts pools the operator had left running, then carries out the saved plan under the usual seat and capacity rules.
    public func restore() async {
        restoreBlocked = []
        await restorePools()
        await restorePlan()
        restoredPools = true
        restoredPlan = true
    }

    /// Records that the operator started these pools. Shutdown drain does not call this.
    public func recordStarted(_ started: [RunnerPool]) {
        guard !frozen else {
            return
        }
        for pool in started {
            intent[pool] = true
        }
        poolState.save(intent)
    }

    /// Records that the operator stopped or drained every pool.
    public func recordStopped() {
        guard !frozen else {
            return
        }
        intent = PoolIntent()
        poolState.save(intent)
    }

    /// Records one pool the menu bar started or stopped.
    public func record(pool: RunnerPool, started: Bool) {
        guard !frozen else {
            return
        }
        intent[pool] = started
        poolState.save(intent)
    }

    /// Stops recording so a shutdown drain cannot rewrite the pools as stopped.
    public func freeze() {
        frozen = true
    }

    private func restorePools() async {
        let targets = RunnerPool.allCases.filter { intent[$0] && count(of: $0) > 0 }
        guard !targets.isEmpty else {
            return
        }
        if settings.runnersServedElsewhere {
            restoreBlocked.append(RestoreBlock(target: "pools", reasons: ["Served outside Tartelet"]))
            return
        }
        var reasons: [String] = []
        for pool in targets where !pools.fleet(pool).isStarted {
            let configuration = ConfigurationState(
                pool: pool, settingsStore: settings,
                virtualMachineSSHCredentialsStore: sshCredentialsStores[pool] ?? MissingRestoreSSH.shared,
                githubCredentialsStore: gitHubCredentialsStore
            )
            if case .ready = configuration {
                // Ready pools may start.
            } else {
                reasons.append("\(pool.title): \(configuration.shortInstruction)")
            }
            let machines = count(of: pool)
            if let refusal = pools.refusalToStart(pool, numberOfMachines: machines) {
                reasons.append(refusal)
            }
        }
        if !reasons.isEmpty {
            restoreBlocked.append(RestoreBlock(target: "pools", reasons: reasons))
            return
        }
        if let capacityReasons = await capacityReasons(for: targets) {
            restoreBlocked.append(RestoreBlock(target: "pools", reasons: capacityReasons))
            return
        }
        for pool in targets where !pools.fleet(pool).isStarted {
            let machines = count(of: pool)
            if !pools.start(pool, numberOfMachines: machines) {
                let refusal = pools.startRefusals[pool] ?? "\(pool.title) did not start."
                restoreBlocked.append(RestoreBlock(target: pool.rawValue, reasons: [refusal]))
            }
        }
    }

    private func restorePlan() async {
        guard let slots else {
            return
        }
        await slots.tick()
        guard let observation = try? await slots.observe(), let assessment = observation.assessment,
              assessment.state == .blocked else {
            return
        }
        let reasons = assessment.blocked.map(\.message)
        if !reasons.isEmpty {
            restoreBlocked.append(RestoreBlock(target: "slots", reasons: reasons))
        }
    }

    private func capacityReasons(for targets: [RunnerPool]) async -> [String]? {
        var templates: [RunnerPool: String] = [:]
        var counts: [RunnerPool: Int] = [:]
        for pool in RunnerPool.allCases {
            counts[pool] = targets.contains(pool) ? count(of: pool) : 0
            if let name = templateName(of: pool) {
                templates[pool] = name
            }
        }
        let maximumCounts = Dictionary(uniqueKeysWithValues: RunnerPool.allCases.map { ($0, pools.fleet($0).maximumNumberOfMachines) })
        do {
            let reading = try await readCapacity(templates)
            let estimate = CapacityEstimate(reading: reading, counts: counts, maximumCounts: maximumCounts)
            switch estimate.decision {
            case .admit:
                return nil
            case let .hold(holdReasons):
                return holdReasons.map(\.description)
            case nil:
                let missing = targets.filter { reading.templates[$0] == nil }
                return missing.map { "\($0.title) has a count but no readable template" }
            }
        } catch {
            return [error.localizedDescription]
        }
    }

    private func count(of pool: RunnerPool) -> Int {
        switch pool {
        case .macOS:
            settings.numberOfVirtualMachines
        case .linux:
            settings.numberOfLinuxVirtualMachines
        }
    }

    private func templateName(of pool: RunnerPool) -> String? {
        let machine: SettingsDomain.VirtualMachine
        switch pool {
        case .macOS:
            machine = settings.virtualMachine
        case .linux:
            machine = settings.linuxVirtualMachine
        }
        return machine.templateName
    }
}

private final class MissingRestoreSSH: VirtualMachineSSHCredentialsStore {
    static let shared = MissingRestoreSSH()
    var username: String? { nil }
    var password: String? { nil }
    func setUsername(_ username: String?) {}
    func setPassword(_ password: String?) {}
}
