/// Everything an estimate needs, read once from the host and the admission without reserving anything.
public struct HostCapacityReading: Equatable, Sendable {
    public var policy: CapacityPolicy
    public var snapshot: HostSnapshot
    /// Specs of the pools' templates that could be read.
    public var templates: [RunnerPool: GuestSpec]
    /// Reservations the admission holds for running and starting managed guests.
    public var committed: [ManagedGuest]

    public init(policy: CapacityPolicy, snapshot: HostSnapshot, templates: [RunnerPool: GuestSpec], committed: [ManagedGuest]) {
        self.policy = policy
        self.snapshot = snapshot
        self.templates = templates
        self.committed = committed
    }
}

/// The saved counts of both pools judged by the admission's own policy. Managed guests that already hold a
/// reservation count as part of their pool's configured count, so they are charged once.
public struct CapacityEstimate: Equatable, Sendable {
    public enum FitLimit: Equatable, Sendable {
        case shortfall(CapacityShortfall)
        case poolMaximum(Int)
    }

    public enum LinuxFit: Equatable, Sendable {
        case fits(Int, limit: FitLimit)
        case macOSDoesNotFit([CapacityShortfall])
        case templateMissing(RunnerPool)
        case unknown(CapacityHoldReason)
    }

    public static let overcommitExamplePercents = [0, 15, 30]

    public var reading: HostCapacityReading
    public var counts: [RunnerPool: Int]
    public var maximumCounts: [RunnerPool: Int]

    public init(reading: HostCapacityReading, counts: [RunnerPool: Int], maximumCounts: [RunnerPool: Int]) {
        self.reading = reading
        self.counts = counts
        self.maximumCounts = maximumCounts
    }

    /// Running guests Tartelet does not manage; nil while the inventory is unknown.
    public var externalGuestCount: Int? {
        guard case let .known(guests) = reading.snapshot.guests else {
            return nil
        }
        return reading.policy.externalGuests(guests, snapshot: reading.snapshot, committed: reading.committed).count
    }

    public var conditions: [CapacityHoldReason] {
        reading.policy.conditions(reading.snapshot)
    }

    /// The decision a start of the saved counts would get now; nil while a pool with a count has no readable template.
    public var decision: CapacityDecision? {
        proposed(counts).map { reading.policy.evaluate(reading.snapshot, committed: reading.committed, proposed: $0) }
    }

    public var usage: [ResourceUsage] {
        reading.policy.usage(reading.snapshot, committed: reading.committed, proposed: proposed(counts) ?? [])
    }

    public var firstExhausted: CapacityShortfall? {
        guard case let .hold(reasons) = decision else {
            return nil
        }
        return reasons.lazy.compactMap { if case let .shortfall(shortfall) = $0 { shortfall } else { nil } }.first
    }

    /// The largest whole Linux count that fits beside `macOSCount` Mac guests, and what stops one more.
    public func linuxFit(macOSCount: Int) -> LinuxFit {
        if case let .unknown(reason) = reading.snapshot.guests {
            return .unknown(.inventoryUnknown(reason))
        }
        if let role = StorageRole.allCases.first(where: { reading.snapshot.storage[$0] == nil }) {
            return .unknown(.missingVolume(role))
        }
        let macOSOnly = [RunnerPool.macOS: macOSCount, .linux: 0]
        guard let macOSProposal = proposed(macOSOnly) else {
            return .templateMissing(.macOS)
        }
        let macOSShortfalls = shortfalls(macOSProposal)
        guard macOSShortfalls.isEmpty else {
            return .macOSDoesNotFit(macOSShortfalls)
        }
        guard reading.templates[.linux] != nil else {
            return .templateMissing(.linux)
        }
        let maximum = maximumCounts[.linux] ?? 0
        for linux in 0 ..< maximum {
            let next = shortfalls(proposed([.macOS: macOSCount, .linux: linux + 1]) ?? [])
            if let first = next.first {
                return .fits(linux, limit: .shortfall(first))
            }
        }
        return .fits(maximum, limit: .poolMaximum(maximum))
    }

    /// The policy's rows for another mix on the same reading, such as a suggestion.
    public func usage(macOSCount: Int, linuxCount: Int) -> [ResourceUsage] {
        reading.policy.usage(reading.snapshot, committed: reading.committed, proposed: proposed([.macOS: macOSCount, .linux: linuxCount]) ?? [])
    }

    public var memory: MemoryEstimate {
        let policy = reading.policy
        let snapshot = reading.snapshot
        let conservative = snapshot.physicalMemoryBytes - min(policy.hostMemoryReserveBytes, snapshot.physicalMemoryBytes)
        let gib = UInt64(1) << 30
        return MemoryEstimate(
            physicalBytes: snapshot.physicalMemoryBytes,
            reserveBytes: policy.hostMemoryReserveBytes,
            guestBytes: usage.first { $0.resource == .memory }?.guests,
            conservativeBudgetBytes: conservative,
            swapUsedBytes: snapshot.swapUsedBytes,
            swapGrowthAllowanceBytes: policy.swapGrowthAllowanceBytes,
            startupHeadroomBytes: policy.startupHeadroomBytes,
            startupFreeBytes: snapshot.storage[.startup].map { min($0.volumeAvailableBytes, $0.containerFreeBytes) },
            scenarios: Self.overcommitExamplePercents.map { percent in
                let extra = snapshot.physicalMemoryBytes * UInt64(percent) / 100
                return OvercommitScenario(
                    percent: percent,
                    virtualMachineBudgetBytes: conservative + extra,
                    startupAllowanceBytes: policy.startupHeadroomBytes + policy.swapGrowthAllowanceBytes + (extra + gib - 1) / gib * gib
                )
            }
        )
    }

    public var storage: StorageEstimate {
        let policy = reading.policy
        let pending = proposed(counts) ?? []
        var growth: [GuestOS: UInt64] = [:]
        var guestCounts: [GuestOS: Int] = [:]
        for guest in reading.committed {
            growth[guest.spec.os, default: 0] += policy.outstandingWrites(guest, in: reading.snapshot)
            guestCounts[guest.spec.os, default: 0] += 1
        }
        for spec in pending {
            growth[spec.os, default: 0] += policy.peakDiskWriteBytes[spec.os] ?? 0
            guestCounts[spec.os, default: 0] += 1
        }
        let scopes = usage.filter { if case .storage = $0.resource { true } else { false } }
        return StorageEstimate(
            scopes: scopes,
            growth: growth,
            guestCounts: guestCounts,
            perGuestBytes: policy.peakDiskWriteBytes,
            cacheGrowthBytes: policy.cacheGrowthBytes,
            heldFreeBytes: policy.cleanupHeadroomBytes,
            startupHeadroomBytes: policy.startupHeadroomBytes,
            swapGrowthAllowanceBytes: policy.swapGrowthAllowanceBytes,
            isShared: scopes.contains { scope in
                guard case let .storage(_, roles) = scope.resource else {
                    return false
                }
                return roles.contains(.startup) && roles.contains(.virtualMachines)
            },
            unmeasuredRunningGuests: reading.committed.filter { policy.writtenBytes($0, in: reading.snapshot) == nil }.count
        )
    }
}

public struct OvercommitScenario: Equatable, Sendable {
    public var percent: Int
    public var virtualMachineBudgetBytes: UInt64
    public var startupAllowanceBytes: UInt64

    /// Only the conservative scenario has been run on real hosts; the others never feed admission or a suggestion.
    public var isTested: Bool {
        percent == 0
    }
}

public struct MemoryEstimate: Equatable, Sendable {
    public var physicalBytes: UInt64
    public var reserveBytes: UInt64
    /// Memory of every guest, external and managed; nil while the inventory is unknown.
    public var guestBytes: UInt64?
    /// Physical memory minus the host reserve: the only budget that admits guests.
    public var conservativeBudgetBytes: UInt64
    public var swapUsedBytes: UInt64?
    /// A suggested allowance for further swap growth. macOS sizes swap itself; Tartelet never sets or reserves it.
    public var swapGrowthAllowanceBytes: UInt64
    public var startupHeadroomBytes: UInt64
    public var startupFreeBytes: UInt64?
    public var scenarios: [OvercommitScenario]
}

public struct StorageEstimate: Equatable, Sendable {
    /// One row per device whose free space the demands share.
    public var scopes: [ResourceUsage]
    /// Remaining write budget of each OS's managed guests, running and new.
    public var growth: [GuestOS: UInt64]
    /// Managed guests, running and new, behind each OS's growth.
    public var guestCounts: [GuestOS: Int]
    /// Peak write budget of one new guest of each OS.
    public var perGuestBytes: [GuestOS: UInt64]
    public var cacheGrowthBytes: UInt64
    public var heldFreeBytes: UInt64
    public var startupHeadroomBytes: UInt64
    public var swapGrowthAllowanceBytes: UInt64
    /// True when the VM library and the startup drive draw on the same free space.
    public var isShared: Bool
    /// Running managed guests whose growth so far is not measured, so their full budget is still charged.
    public var unmeasuredRunningGuests: Int

    public var virtualMachineDemandBytes: UInt64 {
        growth.values.reduce(0, +) + cacheGrowthBytes + heldFreeBytes
    }

    public var startupDemandBytes: UInt64 {
        startupHeadroomBytes + swapGrowthAllowanceBytes
    }
}

private extension CapacityEstimate {
    /// New guests needed to reach `counts`, beyond those already holding a reservation; nil when a needed template is unknown.
    func proposed(_ counts: [RunnerPool: Int]) -> [GuestSpec]? {
        var specs: [GuestSpec] = []
        for pool in RunnerPool.allCases {
            let running = reading.committed.filter { $0.spec.os == pool.guestOS }.count
            let additional = max(0, (counts[pool] ?? 0) - running)
            guard additional > 0 else {
                continue
            }
            guard let spec = reading.templates[pool] else {
                return nil
            }
            specs += Array(repeating: spec, count: additional)
        }
        return specs
    }

    func shortfalls(_ proposed: [GuestSpec]) -> [CapacityShortfall] {
        guard !proposed.isEmpty else {
            return []
        }
        return reading.policy.usage(reading.snapshot, committed: reading.committed, proposed: proposed)
            .filter(\.blocksStart)
            .map(\.shortfall)
    }
}
