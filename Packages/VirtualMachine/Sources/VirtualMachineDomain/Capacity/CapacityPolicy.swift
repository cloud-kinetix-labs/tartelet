public struct ManagedGuest: Equatable, Sendable {
    public var name: String
    public var spec: GuestSpec
    public var writtenBytes: UInt64

    public init(name: String, spec: GuestSpec, writtenBytes: UInt64 = 0) {
        self.name = name
        self.spec = spec
        self.writtenBytes = writtenBytes
    }
}

public enum CapacityResource: Hashable, Sendable {
    case cpu
    case memory
    case macOSGuests
    case storage(device: String, roles: [StorageRole])
}

public struct CapacityShortfall: Equatable, Sendable, CustomStringConvertible {
    public var resource: CapacityResource
    public var required: UInt64
    public var available: UInt64
    /// True when reserves, external guests and managed guests already exceed the resource before the proposed start.
    public var isReserveBreached: Bool

    public var deficit: UInt64 {
        required - available
    }

    public init(resource: CapacityResource, required: UInt64, available: UInt64, isReserveBreached: Bool = false) {
        self.resource = resource
        self.required = required
        self.available = available
        self.isReserveBreached = isReserveBreached
    }

    public var description: String {
        let prefix = isReserveBreached ? "Reserve breached" : "Not enough"
        switch resource {
        case .cpu:
            return "\(prefix): CPU needs \(required) cores, host has \(available)"
        case .memory:
            return "\(prefix): memory needs \(gib(required)), host has \(gib(available))"
        case .macOSGuests:
            return "\(prefix): macOS guests would reach \(required), limit is \(available)"
        case let .storage(device, roles):
            let names = roles.map(\.rawValue).joined(separator: ", ")
            return "\(prefix): \(names) on \(device) need \(gib(required)), \(gib(available)) free, short by \(gib(deficit))"
        }
    }

    private func gib(_ bytes: UInt64) -> String {
        let value = Double(bytes) / Double(1 << 30)
        return value.rounded() == value ? "\(Int(value)) GiB" : String(format: "%.1f GiB", value)
    }
}

/// One resource as the policy sees it. Storage has no external share: bytes other guests wrote already reduced free space.
public struct ResourceUsage: Equatable, Sendable {
    public var resource: CapacityResource
    /// Held back for the host: CPU and memory reserves, or storage kept free, cache growth and startup allowances.
    public var reserved: UInt64
    /// Guests Tartelet does not manage.
    public var external: UInt64
    /// Managed guests already running or starting. For storage, only their remaining write budget.
    public var committed: UInt64
    public var proposed: UInt64
    public var available: UInt64

    public init(resource: CapacityResource, reserved: UInt64, external: UInt64, committed: UInt64, proposed: UInt64, available: UInt64) {
        self.resource = resource
        self.reserved = reserved
        self.external = external
        self.committed = committed
        self.proposed = proposed
        self.available = available
    }

    public var managed: UInt64 {
        committed + proposed
    }

    public var guests: UInt64 {
        external + managed
    }

    public var needed: UInt64 {
        reserved + guests
    }

    public var remaining: Int64 {
        Int64(available) - Int64(needed)
    }

    /// CPU, memory and macOS slots block only a start that asks for them; storage reserves block any start.
    public var blocksStart: Bool {
        guard needed > available else {
            return false
        }
        if case .storage = resource {
            return true
        }
        return proposed > 0
    }

    public var shortfall: CapacityShortfall {
        CapacityShortfall(resource: resource, required: needed, available: available, isReserveBreached: needed - proposed > available)
    }
}

public enum CapacityHoldReason: Equatable, Sendable, CustomStringConvertible {
    case memoryPressure(MemoryPressure)
    case missingVolume(StorageRole)
    case inventoryUnknown(String)
    case snapshotUnavailable(String)
    case shortfall(CapacityShortfall)

    public var description: String {
        switch self {
        case let .memoryPressure(level):
            return "Memory pressure is \(level.rawValue)"
        case let .missingVolume(role):
            return "The \(role.rawValue) volume is missing"
        case let .inventoryUnknown(reason):
            return "Running guests are unknown: \(reason)"
        case let .snapshotUnavailable(reason):
            return "Host capacity could not be read: \(reason)"
        case let .shortfall(shortfall):
            return shortfall.description
        }
    }
}

public enum CapacityDecision: Equatable, Sendable {
    case admit
    case hold([CapacityHoldReason])
}

/// The limits a person sets, read again for every start.
public struct CapacityLimits: Equatable, Sendable {
    public var highestStartPressure: MemoryPressure
    public var cpuOvercommit: Int

    public init(highestStartPressure: MemoryPressure = .normal, cpuOvercommit: Int = 1) {
        self.highestStartPressure = highestStartPressure
        self.cpuOvercommit = cpuOvercommit
    }
}

/// The single decision used both to estimate a fleet and to admit each start.
/// Default budgets are conservative placeholders until measured on representative jobs.
public struct CapacityPolicy: Equatable, Sendable {
    public var hostCPUReserve: Int
    public var hostMemoryReserveBytes: UInt64
    public var maximumMacOSGuests: Int
    public var peakDiskWriteBytes: [GuestOS: UInt64]
    public var cacheGrowthBytes: UInt64
    public var cleanupHeadroomBytes: UInt64
    public var startupHeadroomBytes: UInt64
    public var swapGrowthAllowanceBytes: UInt64
    /// The highest memory pressure at which a start is still admitted. Critical pressure always holds a start,
    /// whatever is set here.
    public var highestStartPressure: MemoryPressure
    /// How many virtual CPUs may be promised per physical core. One keeps every guest on its own core.
    public var cpuOvercommit: Int

    public init(
        hostCPUReserve: Int = 4,
        hostMemoryReserveBytes: UInt64 = 12 << 30,
        maximumMacOSGuests: Int = 2,
        peakDiskWriteBytes: [GuestOS: UInt64] = [.macOS: 24 << 30, .linux: 12 << 30],
        cacheGrowthBytes: UInt64 = 16 << 30,
        cleanupHeadroomBytes: UInt64 = 20 << 30,
        startupHeadroomBytes: UInt64 = 20 << 30,
        swapGrowthAllowanceBytes: UInt64 = 8 << 30,
        highestStartPressure: MemoryPressure = .normal,
        cpuOvercommit: Int = 1
    ) {
        self.hostCPUReserve = hostCPUReserve
        self.hostMemoryReserveBytes = hostMemoryReserveBytes
        self.maximumMacOSGuests = maximumMacOSGuests
        self.peakDiskWriteBytes = peakDiskWriteBytes
        self.cacheGrowthBytes = cacheGrowthBytes
        self.cleanupHeadroomBytes = cleanupHeadroomBytes
        self.startupHeadroomBytes = startupHeadroomBytes
        self.swapGrowthAllowanceBytes = swapGrowthAllowanceBytes
        self.highestStartPressure = highestStartPressure
        self.cpuOvercommit = cpuOvercommit
    }

    public func estimate(_ snapshot: HostSnapshot, committed: [ManagedGuest], proposed: [GuestSpec]) -> CapacityDecision {
        evaluate(snapshot, committed: committed, proposed: proposed)
    }

    /// Holds that do not depend on how many guests are proposed.
    public func conditions(_ snapshot: HostSnapshot) -> [CapacityHoldReason] {
        var reasons: [CapacityHoldReason] = []
        if snapshot.memoryPressure == .critical || snapshot.memoryPressure > highestStartPressure {
            reasons.append(.memoryPressure(snapshot.memoryPressure))
        }
        reasons += StorageRole.allCases.filter { snapshot.storage[$0] == nil }.map(CapacityHoldReason.missingVolume)
        if case let .unknown(reason) = snapshot.guests {
            reasons.append(.inventoryUnknown(reason))
        }
        return reasons
    }

    public func evaluate(_ snapshot: HostSnapshot, committed: [ManagedGuest], proposed: [GuestSpec]) -> CapacityDecision {
        guard !proposed.isEmpty else {
            return .admit
        }
        let reasons = conditions(snapshot) + usage(snapshot, committed: committed, proposed: proposed)
            .filter(\.blocksStart)
            .map { .shortfall($0.shortfall) }
        return reasons.isEmpty ? .admit : .hold(reasons)
    }

    /// What each resource needs and has. CPU, memory and macOS slots need a known inventory; storage needs every volume.
    /// The same rows decide admission, so an estimate built from them cannot disagree with a start.
    public func usage(_ snapshot: HostSnapshot, committed: [ManagedGuest], proposed: [GuestSpec]) -> [ResourceUsage] {
        guard case let .known(guests) = snapshot.guests else {
            return []
        }
        let external = externalGuests(guests, snapshot: snapshot, committed: committed)
        var rows = computeUsage(external: external, committed: committed.map(\.spec), proposed: proposed, snapshot: snapshot)
        if StorageRole.allCases.allSatisfy({ snapshot.storage[$0] != nil }) {
            rows += storageUsage(snapshot, committed: committed, proposed: proposed)
        }
        return rows
    }

    public func storageDemand(
        _ snapshot: HostSnapshot,
        committed: [ManagedGuest],
        proposed: [GuestSpec]
    ) -> [StorageRole: UInt64] {
        storageDemandParts(snapshot, committed: committed, proposed: proposed).mapValues(\.total)
    }

    /// Bytes a managed guest's clone has written, preferring the snapshot's measurement of its directory.
    /// Nil when neither the snapshot nor the reservation knows, so the full budget stays charged.
    public func writtenBytes(_ guest: ManagedGuest, in snapshot: HostSnapshot) -> UInt64? {
        if case let .known(guests) = snapshot.guests {
            let directory = snapshot.managedVirtualMachinesDirectory + "/" + guest.name
            let measured = guests.filter { $0.vmDirectory == directory }.compactMap(\.writtenBytes).max()
            if let measured {
                return measured
            }
        }
        return guest.writtenBytes > 0 ? guest.writtenBytes : nil
    }

    /// Remaining write budget of a managed guest. Writes beyond the budget mean the budget or the measurement is wrong,
    /// so the full budget stays charged.
    public func outstandingWrites(_ guest: ManagedGuest, in snapshot: HostSnapshot) -> UInt64 {
        let budget = peakDiskWriteBytes[guest.spec.os] ?? 0
        let written = writtenBytes(guest, in: snapshot) ?? 0
        return written <= budget ? budget - written : budget
    }
}

extension CapacityPolicy {
    func externalGuests(_ guests: [RunningGuest], snapshot: HostSnapshot, committed: [ManagedGuest]) -> [GuestSpec] {
        let managedDirectories = Set(committed.map { snapshot.managedVirtualMachinesDirectory + "/" + $0.name })
        return guests.filter { !managedDirectories.contains($0.vmDirectory) }.map(\.spec)
    }
}

private extension CapacityPolicy {
    struct StorageDemandParts {
        var reserved: UInt64 = 0
        var committed: UInt64 = 0
        var proposed: UInt64 = 0

        var total: UInt64 {
            reserved + committed + proposed
        }
    }

    func storageDemandParts(_ snapshot: HostSnapshot, committed: [ManagedGuest], proposed: [GuestSpec]) -> [StorageRole: StorageDemandParts] {
        [
            .virtualMachines: StorageDemandParts(
                reserved: cleanupHeadroomBytes,
                committed: committed.reduce(0) { $0 + outstandingWrites($1, in: snapshot) },
                proposed: proposed.reduce(0) { $0 + (peakDiskWriteBytes[$1.os] ?? 0) }
            ),
            .cache: StorageDemandParts(reserved: cacheGrowthBytes),
            .startup: StorageDemandParts(reserved: startupHeadroomBytes + swapGrowthAllowanceBytes)
        ]
    }

    func virtualCPUBudget(_ snapshot: HostSnapshot) -> UInt64 {
        UInt64(snapshot.physicalCPUCount * max(cpuOvercommit, 1))
    }

    func computeUsage(external: [GuestSpec], committed: [GuestSpec], proposed: [GuestSpec], snapshot: HostSnapshot) -> [ResourceUsage] {
        struct Measure {
            let resource: CapacityResource
            let reserved: UInt64
            let available: UInt64
            let amount: (GuestSpec) -> UInt64
        }
        let virtualCPUs: (GuestSpec) -> UInt64 = { UInt64($0.cpuCount) }
        let cpuBudget = virtualCPUBudget(snapshot)
        let measures = [
            Measure(resource: .cpu, reserved: UInt64(hostCPUReserve), available: cpuBudget, amount: virtualCPUs),
            Measure(resource: .memory, reserved: hostMemoryReserveBytes, available: snapshot.physicalMemoryBytes) { $0.memoryBytes },
            Measure(resource: .macOSGuests, reserved: 0, available: UInt64(maximumMacOSGuests)) { $0.os == .macOS ? 1 : 0 }
        ]
        return measures.map { measure in
            ResourceUsage(
                resource: measure.resource,
                reserved: measure.reserved,
                external: external.reduce(0) { $0 + measure.amount($1) },
                committed: committed.reduce(0) { $0 + measure.amount($1) },
                proposed: proposed.reduce(0) { $0 + measure.amount($1) },
                available: measure.available
            )
        }
    }

    func storageUsage(_ snapshot: HostSnapshot, committed: [ManagedGuest], proposed: [GuestSpec]) -> [ResourceUsage] {
        let demand = storageDemandParts(snapshot, committed: committed, proposed: proposed)
        // Roles on one APFS container share its free space. A quota only matters when it leaves less than that.
        var scopes: [(device: String, available: UInt64, roles: [StorageRole])] = []
        func add(_ role: StorageRole, device: String, available: UInt64) {
            if let index = scopes.firstIndex(where: { $0.device == device }) {
                scopes[index].roles.append(role)
            } else {
                scopes.append((device, available, [role]))
            }
        }
        for role in StorageRole.allCases {
            if let location = snapshot.storage[role] {
                add(role, device: location.container, available: location.containerFreeBytes)
            }
        }
        for role in StorageRole.allCases {
            if let location = snapshot.storage[role], location.volumeAvailableBytes < location.containerFreeBytes {
                add(role, device: location.volume, available: location.volumeAvailableBytes)
            }
        }
        return scopes.map { scope in
            let parts = scope.roles.compactMap { demand[$0] }
            return ResourceUsage(
                resource: .storage(device: scope.device, roles: scope.roles),
                reserved: parts.reduce(0) { $0 + $1.reserved },
                external: 0,
                committed: parts.reduce(0) { $0 + $1.committed },
                proposed: parts.reduce(0) { $0 + $1.proposed },
                available: scope.available
            )
        }
    }
}
