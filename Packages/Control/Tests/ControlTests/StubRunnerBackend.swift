import Foundation
import SettingsDomain
import VirtualMachineDomain

/// A runner backend with no Tart guest and no GitHub job: clone, run and delete stay in process.
/// `start` waits until the test finishes that guest, so drain can be observed while a job is still running.
final class StubRunnerHost: @unchecked Sendable {
    private let lock = NSLock()
    private var storedRunning: Set<String> = []
    private var finished: Set<String> = []
    private var storedEvents: [String] = []

    var running: Set<String> {
        lock.withLock { storedRunning }
    }

    var events: [String] {
        lock.withLock { storedEvents }
    }

    func finish(_ name: String) {
        lock.withLock { _ = finished.insert(name) }
    }

    func finishAll() {
        lock.withLock { finished.formUnion(storedRunning) }
    }

    func clone(_ name: String) {
        lock.withLock { storedEvents.append("clone \(name)") }
    }

    func delete(_ name: String) {
        lock.withLock {
            storedEvents.append("delete \(name)")
            storedRunning.remove(name)
            finished.remove(name)
        }
    }

    func run(_ name: String) async throws {
        lock.withLock {
            storedRunning.insert(name)
            storedEvents.append("run \(name)")
        }
        defer {
            lock.withLock {
                storedRunning.remove(name)
                finished.remove(name)
            }
        }
        while !lock.withLock({ finished.contains(name) }) {
            try Task.checkCancellation()
            try await Task.sleep(for: .milliseconds(5))
        }
    }
}

/// The template a pool clones. `canStart` follows the saved template, as `SettingsVirtualMachine` does.
struct StubRunnerVirtualMachine: VirtualMachineDomain.VirtualMachine {
    let name: String
    let host: StubRunnerHost
    let templateName: @Sendable () -> String?
    var isClone = false

    var canStart: Bool {
        isClone || templateName() != nil
    }

    func start() async throws {
        try await host.run(name)
    }

    func clone(named newName: String) async throws -> VirtualMachineDomain.VirtualMachine {
        host.clone(newName)
        return Self(name: newName, host: host, templateName: templateName, isClone: true)
    }

    func delete() async throws {
        host.delete(name)
    }

    func getIPAddress() async throws -> String {
        "192.168.64.2"
    }
}

/// The same roomy host `FixedHost` reports, with memory pressure a test can raise so capacity refuses a start.
final class ControlTestHost: HostSnapshotProvider, @unchecked Sendable {
    private let lock = NSLock()
    private var storedPressure: MemoryPressure = .normal
    private var storedDelay: Duration = .zero
    var specs = [
        "mac-template": GuestSpec(os: .macOS, cpuCount: 3, memoryBytes: 4 * gib),
        "linux-template": GuestSpec(os: .linux, cpuCount: 2, memoryBytes: 4 * gib)
    ]

    /// How long each host read takes, so a test can act while a command waits on one.
    var readDelay: Duration {
        get { lock.withLock { storedDelay } }
        set { lock.withLock { storedDelay = newValue } }
    }

    /// The guests the host reports as running.
    var guests: GuestInventory = .known([])

    var memoryPressure: MemoryPressure {
        get { lock.withLock { storedPressure } }
        set { lock.withLock { storedPressure = newValue } }
    }

    func snapshot(template: String) async throws -> StartSnapshot {
        StartSnapshot(host: try await hostSnapshot(), template: try await guestSpec(template: template))
    }

    func hostSnapshot() async throws -> HostSnapshot {
        if readDelay > .zero {
            try await Task.sleep(for: readDelay)
        }
        let roomy = StorageLocation(volume: "disk9s1", container: "disk9", containerFreeBytes: 4_000 * gib, volumeAvailableBytes: 4_000 * gib)
        return HostSnapshot(
            physicalCPUCount: 18, physicalMemoryBytes: 36 * gib, memoryPressure: memoryPressure, guests: guests,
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

extension SettingsDomain.VirtualMachine {
    var selectedTemplateName: String? {
        if case let .virtualMachine(name) = self {
            return name
        }
        return nil
    }
}

extension World {
    /// Templates, counts, SSH logins and a GitHub App, so `pool start` can pass the menu bar's readiness check.
    func configurePoolsReady(linuxCount: Int = 1) {
        settings[pool: .macOS, \.virtualMachine] = .virtualMachine("mac-template")
        settings[pool: .linux, \.virtualMachine] = .virtualMachine("linux-template")
        settings[pool: .macOS, \.numberOfVirtualMachines] = 1
        settings[pool: .linux, \.numberOfVirtualMachines] = linuxCount
        for pool in RunnerPool.allCases {
            ssh[pool]?.username = "runner"
            ssh[pool]?.password = "secret"
        }
        gitHub.appId = "1"
        gitHub.privateKey = Data("key".utf8)
        gitHub.organizationName = "example-org"
    }

    func stopPools() {
        runners.finishAll()
        for pool in RunnerPool.allCases {
            pools.fleet(pool).stopImmediately()
        }
    }
}
