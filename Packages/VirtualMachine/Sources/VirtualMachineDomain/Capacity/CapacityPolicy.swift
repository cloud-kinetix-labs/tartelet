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

/// The single decision used both to estimate a fleet and to admit each start.
/// Default budgets are conservative placeholders until measured on representative jobs.
public struct CapacityPolicy: Sendable {
    public var hostCPUReserve: Int
    public var hostMemoryReserveBytes: UInt64
    public var maximumMacOSGuests: Int
    public var peakDiskWriteBytes: [GuestOS: UInt64]
    public var cacheGrowthBytes: UInt64
    public var cleanupHeadroomBytes: UInt64
    public var startupHeadroomBytes: UInt64
    public var swapGrowthAllowanceBytes: UInt64

    public init(
        hostCPUReserve: Int = 4,
        hostMemoryReserveBytes: UInt64 = 12 << 30,
        maximumMacOSGuests: Int = 2,
        peakDiskWriteBytes: [GuestOS: UInt64] = [.macOS: 24 << 30, .linux: 12 << 30],
        cacheGrowthBytes: UInt64 = 16 << 30,
        cleanupHeadroomBytes: UInt64 = 20 << 30,
        startupHeadroomBytes: UInt64 = 20 << 30,
        swapGrowthAllowanceBytes: UInt64 = 8 << 30
    ) {
        self.hostCPUReserve = hostCPUReserve
        self.hostMemoryReserveBytes = hostMemoryReserveBytes
        self.maximumMacOSGuests = maximumMacOSGuests
        self.peakDiskWriteBytes = peakDiskWriteBytes
        self.cacheGrowthBytes = cacheGrowthBytes
        self.cleanupHeadroomBytes = cleanupHeadroomBytes
        self.startupHeadroomBytes = startupHeadroomBytes
        self.swapGrowthAllowanceBytes = swapGrowthAllowanceBytes
    }

    public func estimate(_ snapshot: HostSnapshot, committed: [ManagedGuest], proposed: [GuestSpec]) -> CapacityDecision {
        evaluate(snapshot, committed: committed, proposed: proposed)
    }

    public func evaluate(_ snapshot: HostSnapshot, committed: [ManagedGuest], proposed: [GuestSpec]) -> CapacityDecision {
        guard !proposed.isEmpty else {
            return .admit
        }
        var reasons: [CapacityHoldReason] = []
        if snapshot.memoryPressure != .normal {
            reasons.append(.memoryPressure(snapshot.memoryPressure))
        }
        let missingRoles = StorageRole.allCases.filter { snapshot.storage[$0] == nil }
        reasons += missingRoles.map(CapacityHoldReason.missingVolume)
        switch snapshot.guests {
        case let .unknown(reason):
            reasons.append(.inventoryUnknown(reason))
        case let .known(guests):
            let external = externalGuests(guests, snapshot: snapshot, committed: committed)
            reasons += computeShortfalls(external: external, committed: committed, proposed: proposed, snapshot: snapshot)
            if missingRoles.isEmpty {
                reasons += storageShortfalls(snapshot, committed: committed, proposed: proposed)
            }
        }
        return reasons.isEmpty ? .admit : .hold(reasons)
    }

    public func storageDemand(
        _ snapshot: HostSnapshot,
        committed: [ManagedGuest],
        proposed: [GuestSpec]
    ) -> [StorageRole: UInt64] {
        let measured: [String: UInt64] = {
            guard case let .known(guests) = snapshot.guests else {
                return [:]
            }
            return Dictionary(guests.compactMap { guest in guest.writtenBytes.map { (guest.vmDirectory, $0) } }) { max($0, $1) }
        }()
        let outstanding = committed.reduce(UInt64(0)) { sum, guest in
            let budget = peakDiskWriteBytes[guest.spec.os] ?? 0
            let written = measured[snapshot.managedVirtualMachinesDirectory + "/" + guest.name] ?? guest.writtenBytes
            // Writes beyond the budget mean the budget or the measurement is wrong, so the full budget stays charged.
            return sum + (written <= budget ? budget - written : budget)
        }
        let incoming = proposed.reduce(UInt64(0)) { $0 + (peakDiskWriteBytes[$1.os] ?? 0) }
        return [
            .virtualMachines: outstanding + incoming + cleanupHeadroomBytes,
            .cache: cacheGrowthBytes,
            .startup: startupHeadroomBytes + swapGrowthAllowanceBytes
        ]
    }
}

private extension CapacityPolicy {
    func externalGuests(_ guests: [RunningGuest], snapshot: HostSnapshot, committed: [ManagedGuest]) -> [GuestSpec] {
        let managedDirectories = Set(committed.map { snapshot.managedVirtualMachinesDirectory + "/" + $0.name })
        return guests.filter { !managedDirectories.contains($0.vmDirectory) }.map(\.spec)
    }

    func computeShortfalls(
        external: [GuestSpec],
        committed: [ManagedGuest],
        proposed: [GuestSpec],
        snapshot: HostSnapshot
    ) -> [CapacityHoldReason] {
        let current = external + committed.map(\.spec)
        let checks: [(CapacityResource, UInt64, UInt64, UInt64)] = [
            (
                .cpu,
                UInt64(hostCPUReserve) + current.reduce(0) { $0 + UInt64($1.cpuCount) },
                proposed.reduce(0) { $0 + UInt64($1.cpuCount) },
                UInt64(snapshot.physicalCPUCount)
            ),
            (
                .memory,
                hostMemoryReserveBytes + current.reduce(0) { $0 + $1.memoryBytes },
                proposed.reduce(0) { $0 + $1.memoryBytes },
                snapshot.physicalMemoryBytes
            ),
            (
                .macOSGuests,
                UInt64(current.filter { $0.os == .macOS }.count),
                UInt64(proposed.filter { $0.os == .macOS }.count),
                UInt64(maximumMacOSGuests)
            )
        ]
        return checks.compactMap { resource, base, incoming, capacity in
            guard incoming > 0, base + incoming > capacity else {
                return nil
            }
            return .shortfall(CapacityShortfall(
                resource: resource,
                required: base + incoming,
                available: capacity,
                isReserveBreached: base > capacity
            ))
        }
    }

    func storageShortfalls(_ snapshot: HostSnapshot, committed: [ManagedGuest], proposed: [GuestSpec]) -> [CapacityHoldReason] {
        let demand = storageDemand(snapshot, committed: committed, proposed: proposed)
        let baseDemand = storageDemand(snapshot, committed: committed, proposed: [])
        var shortfalls: [CapacityHoldReason] = []
        // A quota only matters when it leaves less than the container's shared free space.
        let scopes: [(device: String, available: UInt64, roles: [StorageRole])] = {
            var scopes: [(String, UInt64, [StorageRole])] = []
            for role in StorageRole.allCases {
                guard let location = snapshot.storage[role] else {
                    continue
                }
                if let index = scopes.firstIndex(where: { $0.0 == location.container }) {
                    scopes[index].2.append(role)
                } else {
                    scopes.append((location.container, location.containerFreeBytes, [role]))
                }
            }
            for role in StorageRole.allCases {
                guard let location = snapshot.storage[role], location.volumeAvailableBytes < location.containerFreeBytes else {
                    continue
                }
                if let index = scopes.firstIndex(where: { $0.0 == location.volume }) {
                    scopes[index].2.append(role)
                } else {
                    scopes.append((location.volume, location.volumeAvailableBytes, [role]))
                }
            }
            return scopes
        }()
        for scope in scopes {
            let required = scope.roles.reduce(UInt64(0)) { $0 + (demand[$1] ?? 0) }
            let base = scope.roles.reduce(UInt64(0)) { $0 + (baseDemand[$1] ?? 0) }
            if required > scope.available {
                shortfalls.append(.shortfall(CapacityShortfall(
                    resource: .storage(device: scope.device, roles: scope.roles),
                    required: required,
                    available: scope.available,
                    isReserveBreached: base > scope.available
                )))
            }
        }
        return shortfalls
    }
}
