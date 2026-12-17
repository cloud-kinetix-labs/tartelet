import Foundation
import VirtualMachineDomain

/// A count for each pool, saved together.
public struct RunnerMix: Hashable, Sendable, CustomStringConvertible {
    public var macOS: Int
    public var linux: Int

    public init(macOS: Int, linux: Int) {
        self.macOS = macOS
        self.linux = linux
    }

    public subscript(pool: RunnerPool) -> Int {
        get { pool == .macOS ? macOS : linux }
        set {
            if pool == .macOS {
                macOS = newValue
            } else {
                linux = newValue
            }
        }
    }

    public var total: Int {
        macOS + linux
    }

    public var description: String {
        "\(macOS) macOS, \(linux) Linux"
    }
}

/// What a mix asks of the host: managed guests' CPU and memory, VM library growth with its cache and
/// held-free space, and the startup drive's allowance. The same figures the capacity estimate shows.
public struct MixRequirements: Equatable, Sendable {
    public var cpuCores: Int
    public var memoryBytes: UInt64
    public var virtualMachineStorageBytes: UInt64
    public var startupStorageBytes: UInt64

    public init(cpuCores: Int, memoryBytes: UInt64, virtualMachineStorageBytes: UInt64, startupStorageBytes: UInt64) {
        self.cpuCores = cpuCores
        self.memoryBytes = memoryBytes
        self.virtualMachineStorageBytes = virtualMachineStorageBytes
        self.startupStorageBytes = startupStorageBytes
    }
}

public struct MixFit: Equatable, Sendable {
    /// Nil when a needed template could not be read.
    public var requirements: MixRequirements?
    /// Resources the mix would exhaust, as admission would report them.
    public var shortfalls: [String]
    /// Host conditions that stop any judgement now: unknown guests, a missing volume, memory pressure.
    public var conditions: [String]

    public init(requirements: MixRequirements?, shortfalls: [String], conditions: [String]) {
        self.requirements = requirements
        self.shortfalls = shortfalls
        self.conditions = conditions
    }

    public var fits: Bool {
        requirements != nil && shortfalls.isEmpty && conditions.isEmpty
    }
}

/// One reading of the host, judged by the admission's own `CapacityPolicy`, so a suggestion can never
/// disagree with a start. Built from the same four values as the capacity estimate's `HostCapacityReading`.
public struct AllocationCapacity: Sendable {
    public let policy: CapacityPolicy
    public let snapshot: HostSnapshot
    public let templates: [RunnerPool: GuestSpec]
    /// Running and starting managed guests; they count toward their pool's count, so they are charged once.
    public let committed: [ManagedGuest]

    public init(policy: CapacityPolicy, snapshot: HostSnapshot, templates: [RunnerPool: GuestSpec], committed: [ManagedGuest]) {
        self.policy = policy
        self.snapshot = snapshot
        self.templates = templates
        self.committed = committed
    }

    public func fit(_ mix: RunnerMix) -> MixFit {
        guard let proposed = proposed(mix) else {
            return MixFit(requirements: nil, shortfalls: [], conditions: ["A template for this mix could not be read"])
        }
        let storage = policy.storageDemand(snapshot, committed: committed, proposed: proposed)
        let managed = committed.map(\.spec) + proposed
        let requirements = MixRequirements(
            cpuCores: managed.reduce(0) { $0 + $1.cpuCount },
            memoryBytes: managed.reduce(0) { $0 + $1.memoryBytes },
            virtualMachineStorageBytes: (storage[.virtualMachines] ?? 0) + (storage[.cache] ?? 0),
            startupStorageBytes: storage[.startup] ?? 0
        )
        // A mix the running guests already cover starts nothing, and admission admits it.
        guard case let .hold(reasons) = policy.evaluate(snapshot, committed: committed, proposed: proposed) else {
            return MixFit(requirements: requirements, shortfalls: [], conditions: [])
        }
        var shortfalls: [String] = []
        var conditions: [String] = []
        for reason in reasons {
            if case .shortfall = reason {
                shortfalls.append(reason.description)
            } else {
                conditions.append(reason.description)
            }
        }
        return MixFit(requirements: requirements, shortfalls: shortfalls, conditions: conditions)
    }
}

private extension AllocationCapacity {
    /// New guests needed beyond those already holding a reservation, as the capacity estimate counts them.
    func proposed(_ mix: RunnerMix) -> [GuestSpec]? {
        var specs: [GuestSpec] = []
        for pool in RunnerPool.allCases {
            let os: GuestOS = pool == .macOS ? .macOS : .linux
            let running = committed.filter { $0.spec.os == os }.count
            let additional = max(0, mix[pool] - running)
            guard additional > 0 else {
                continue
            }
            guard let spec = templates[pool] else {
                return nil
            }
            specs += Array(repeating: spec, count: additional)
        }
        return specs
    }
}
