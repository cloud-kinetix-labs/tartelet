import ControlProtocol
import Foundation
import HistoryDomain
import SettingsDomain
import VirtualMachineDomain

/// Reads what `layout size` needs out of the objects the app already holds, so the sizing itself stays a pure function.
enum SizingInput {
    struct Pools {
        var counts: [RunnerPool: Int]
        var maximums: [RunnerPool: Int]
        var templates: [RunnerPool: String]
    }

    static func make(
        reading: HostCapacityReading, machines: [VMLayout.Machine], pools: Pools, history: VMSizing.History?, options: VMSizing.Options,
        isProtected: (String) -> Bool = { _ in false }
    ) -> VMSizing.Input {
        let snapshot = reading.snapshot
        let policy = reading.policy
        var problem: String?
        var guests: [VMSizing.Guest] = []
        switch snapshot.guests {
        case let .known(running):
            guests = running.map { guest(of: $0, snapshot: snapshot, committed: reading.committed, machines: machines, isProtected: isProtected) }
        case let .unknown(reason):
            problem = reason
        }
        let host = VMSizing.Host(
            cpus: snapshot.physicalCPUCount, memoryBytes: snapshot.physicalMemoryBytes, pressure: pressure(snapshot.memoryPressure),
            swapUsedBytes: snapshot.swapUsedBytes, cpuOvercommit: max(policy.cpuOvercommit, 1), cpuReserve: policy.hostCPUReserve,
            memoryReserveBytes: policy.hostMemoryReserveBytes, macOSGuestLimit: policy.maximumMacOSGuests
        )
        var configured: [VMLayout.System: VMSizing.Pool] = [:]
        for pool in RunnerPool.allCases {
            let system: VMLayout.System = pool == .macOS ? .mac : .lnx
            configured[system] = VMSizing.Pool(
                configured: pools.counts[pool] ?? 0, maximum: pools.maximums[pool] ?? 0, template: pools.templates[pool],
                templateSize: reading.templates[pool].map { VMSizing.Size(vcpus: $0.cpuCount, memoryBytes: $0.memoryBytes) }
            )
        }
        return VMSizing.Input(
            host: host, guests: guests, machines: machines, pools: configured,
            history: history, options: options, inventoryProblem: problem
        )
    }

    /// A guest by the name its directory carries; another tool's guest, or a launcher VM, by the name it was given. A guest is
    /// protected when a machine of the layout is, or when `isProtected` says its name is, as it does for a name in a library
    /// the layout does not list.
    static func guest(
        of running: RunningGuest, snapshot: HostSnapshot, committed: [ManagedGuest], machines: [VMLayout.Machine] = [],
        isProtected: (String) -> Bool = { _ in false }
    ) -> VMSizing.Guest {
        let directory = (running.vmDirectory as NSString).lastPathComponent
        let name = running.displayName ?? directory
        let managed = committed.contains { snapshot.managedVirtualMachinesDirectory + "/" + $0.name == running.vmDirectory }
        let inManagedLibrary = running.vmDirectory.hasPrefix(snapshot.managedVirtualMachinesDirectory + "/")
        let os: VMLayout.Guest = switch running.spec.os {
        case .macOS:
            .darwin
        case .linux:
            .linux
        case .other:
            .other
        }
        return VMSizing.Guest(
            name: name, guest: os, size: VMSizing.Size(vcpus: running.spec.cpuCount, memoryBytes: running.spec.memoryBytes), managed: managed,
            foreign: running.spec.os == .other || running.displayName != nil || !inManagedLibrary,
            isProtected: isProtected(name) || isProtected(directory) || machines.contains { $0.isProtected && ($0.name == name || $0.guestName == name) }
        )
    }

    private static func pressure(_ level: MemoryPressure) -> VMSizing.Pressure {
        switch level {
        case .normal:
            .normal
        case .warning:
            .warning
        case .critical:
            .critical
        }
    }
}
