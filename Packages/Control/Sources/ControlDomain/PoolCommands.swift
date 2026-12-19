import ControlProtocol
import Foundation
import GitHubDomain
import SettingsDomain
import VirtualMachineDomain

/// `tartelet pool start|stop|drain`: the same pool objects the menu bar starts and stops.
@MainActor
struct PoolCommands<Store: SettingsStore> {
    let app: ControlAppInfo
    let settingsStore: Store
    let pools: VirtualMachinePools
    let readCapacity: @Sendable ([RunnerPool: String]) async throws -> HostCapacityReading
    let sshCredentialsStores: [RunnerPool: VirtualMachineSSHCredentialsStore]
    let gitHubCredentialsStore: GitHubCredentialsStore
    let maximumCounts: [RunnerPool: Int]

    func handle(_ invocation: ControlInvocation) async -> Data {
        switch invocation.command.words {
        case ["pool", "start"]:
            return await start()
        case ["pool", "stop"]:
            return stop()
        case ["pool", "drain"]:
            return drain()
        default:
            return ControlJSON.failure(.usage, code: "usage", message: "\(invocation.command.name) is not answered by this app", app: app)
        }
    }

    private func start() async -> Data {
        if RunnerPool.allCases.contains(where: { pools.fleet($0).isStopping }) {
            return refuse(.draining, ControlCommands.PoolErrors.draining.when, reasons: stoppingReasons())
        }
        let targets = RunnerPool.allCases.filter { settingsStore[pool: $0, \.numberOfVirtualMachines] > 0 }
        if targets.isEmpty {
            return refuse(.notReady, "No runner pool has a saved count to start.", reasons: ["Every pool's saved count is 0."])
        }
        if targets.allSatisfy({ pools.fleet($0).isStarted && !pools.fleet($0).isStopping }) {
            return reply(projection(action: "start"))
        }
        if let refusal = startRefusal(targets) {
            return refusal
        }
        if let refusal = await capacityRefusal() {
            return refusal
        }
        return startTargets(targets)
    }

    private func startRefusal(_ targets: [RunnerPool]) -> Data? {
        var readiness: [String] = []
        var refusals: [String] = []
        if settingsStore.runnersServedElsewhere {
            readiness.append("Served outside Tartelet")
        }
        for pool in targets where !pools.fleet(pool).isStarted {
            let configuration = ConfigurationState(
                pool: pool, settingsStore: settingsStore,
                virtualMachineSSHCredentialsStore: sshCredentialsStores[pool] ?? MissingSSHCredentials.shared,
                githubCredentialsStore: gitHubCredentialsStore
            )
            if case .ready = configuration {
                // The menu bar starts a pool only when it is ready.
            } else {
                readiness.append("\(pool.title): \(configuration.shortInstruction)")
            }
            let count = settingsStore[pool: pool, \.numberOfVirtualMachines]
            if let refusal = pools.refusalToStart(pool, numberOfMachines: count) {
                refusals.append(refusal)
            }
        }
        if !readiness.isEmpty {
            return refuse(.notReady, "The runner pool cannot start.", reasons: readiness)
        }
        if !refusals.isEmpty {
            return refuse(.refused, "The runner pool cannot start.", reasons: refusals)
        }
        return nil
    }

    private func capacityRefusal() async -> Data? {
        var templates: [RunnerPool: String] = [:]
        var counts: [RunnerPool: Int] = [:]
        for pool in RunnerPool.allCases {
            counts[pool] = settingsStore[pool: pool, \.numberOfVirtualMachines]
            if let name = settingsStore[pool: pool, \.virtualMachine].templateName {
                templates[pool] = name
            }
        }
        do {
            let reading = try await readCapacity(templates)
            let estimate = CapacityEstimate(reading: reading, counts: counts, maximumCounts: maximumCounts)
            switch estimate.decision {
            case .admit:
                return nil
            case let .hold(holdReasons):
                return refuse(.capacity, "The host cannot take the saved pool counts.", reasons: holdReasons.map(\.description))
            case nil:
                let missing = RunnerPool.allCases.filter { (counts[$0] ?? 0) > 0 && reading.templates[$0] == nil }
                return refuse(
                    .notReady, "The runner pool cannot start.",
                    reasons: missing.map { "\($0.title) has a count but no readable template" }
                )
            }
        } catch {
            return refuse(.unavailable, error.localizedDescription, reasons: nil)
        }
    }

    private func startTargets(_ targets: [RunnerPool]) -> Data {
        for pool in targets where !pools.fleet(pool).isStarted {
            let count = settingsStore[pool: pool, \.numberOfVirtualMachines]
            if !pools.start(pool, numberOfMachines: count) {
                let refusal = pools.startRefusals[pool] ?? "\(pool.title) did not start."
                return refuse(.refused, "The runner pool cannot start.", reasons: [refusal])
            }
        }
        return reply(projection(action: "start"))
    }

    private func stop() -> Data {
        for pool in RunnerPool.allCases where pools.fleet(pool).isStarted {
            pools.stopImmediately(pool)
        }
        return reply(projection(action: "stop"))
    }

    private func drain() -> Data {
        for pool in RunnerPool.allCases where pools.fleet(pool).isStarted && !pools.fleet(pool).isStopping {
            pools.stop(pool)
        }
        return reply(projection(action: "drain"))
    }

    private func projection(action: String) -> PoolChangeProjection<Store> {
        PoolChangeProjection(action: action, pools: pools, settingsStore: settingsStore)
    }

    private func stoppingReasons() -> [String] {
        RunnerPool.allCases.compactMap { pool in
            pools.fleet(pool).isStopping ? "\(pool.title) is draining." : nil
        }
    }

    private func reply(_ result: some Encodable) -> Data {
        ControlJSON.line(ControlReply(app: app, result: result))
    }

    private func refuse(_ code: ControlCommands.PoolErrors.Code, _ message: String, reasons: [String]?) -> Data {
        ControlJSON.failure(.refused, code: code.rawValue, message: message, reasons: reasons, app: app)
    }
}

extension ControlCommands.PoolErrors {
    enum Code: String {
        case notReady
        case capacity
        case draining
        case refused
        case unavailable
    }
}

struct PoolChangeProjection<Store: SettingsStore>: Encodable {
    struct Pool: Encodable {
        var started: Bool
        var stopping: Bool
        var count: Int
    }

    var action: String
    var state: String
    var pools: [String: Pool]

    @MainActor
    init(action: String, pools: VirtualMachinePools, settingsStore: Store) {
        self.action = action
        self.pools = Dictionary(uniqueKeysWithValues: RunnerPool.allCases.map { pool in
            let fleet = pools.fleet(pool)
            return (pool.rawValue, Pool(
                started: fleet.isStarted, stopping: fleet.isStopping,
                count: settingsStore[pool: pool, \.numberOfVirtualMachines]
            ))
        })
        if RunnerPool.allCases.contains(where: { pools.fleet($0).isStopping }) {
            state = "draining"
        } else if pools.isAnyStarted {
            state = "started"
        } else {
            state = "stopped"
        }
    }
}

private final class MissingSSHCredentials: VirtualMachineSSHCredentialsStore {
    static let shared = MissingSSHCredentials()
    var username: String? { nil }
    var password: String? { nil }
    func setUsername(_ username: String?) {}
    func setPassword(_ password: String?) {}
}
