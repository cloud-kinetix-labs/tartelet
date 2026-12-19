import Foundation

public enum GuestOS: String, Sendable {
    case macOS = "darwin"
    case linux
    /// A guest outside Tart, such as a QEMU virtual machine, whose system is not known. It never counts as macOS.
    case other
}

public struct GuestSpec: Equatable, Sendable {
    public var os: GuestOS
    public var cpuCount: Int
    public var memoryBytes: UInt64

    public init(os: GuestOS, cpuCount: Int, memoryBytes: UInt64) {
        self.os = os
        self.cpuCount = cpuCount
        self.memoryBytes = memoryBytes
    }
}

public struct RunningGuest: Equatable, Sendable {
    public var vmDirectory: String
    public var spec: GuestSpec
    /// Bytes the guest's clone has written since it was cloned, which free space already reflects. Nil when not measured.
    public var writtenBytes: UInt64?
    /// A name safe to show for a guest outside Tart, taken from QEMU's `-name` option; nil when it has none.
    public var displayName: String?
    /// The processes that started this guest's process, nearest first, up to but not including the system's own.
    /// Empty when they are not known.
    public var ancestorProcessIDs: [Int32]

    public init(
        vmDirectory: String,
        spec: GuestSpec,
        writtenBytes: UInt64? = nil,
        displayName: String? = nil,
        ancestorProcessIDs: [Int32] = []
    ) {
        self.vmDirectory = vmDirectory
        self.spec = spec
        self.writtenBytes = writtenBytes
        self.displayName = displayName
        self.ancestorProcessIDs = ancestorProcessIDs
    }
}

public enum GuestInventory: Equatable, Sendable {
    case known([RunningGuest])
    case unknown(String)

    /// The guests Apple's two-virtual-machine limit applies to; nil while the inventory is unknown.
    /// A QEMU or Linux guest never takes one of those seats.
    public var macOSGuestCount: Int? {
        guard case let .known(guests) = self else {
            return nil
        }
        return guests.filter { $0.spec.os == .macOS }.count
    }
}

public enum MemoryPressure: String, Codable, Sendable, Comparable {
    case normal
    case warning
    case critical

    private var rank: Int {
        switch self {
        case .normal:
            0
        case .warning:
            1
        case .critical:
            2
        }
    }

    public static func < (lhs: Self, rhs: Self) -> Bool {
        lhs.rank < rhs.rank
    }
}

public enum StorageRole: String, CaseIterable, Sendable {
    case virtualMachines = "VM library"
    case cache = "Tart cache"
    case startup = "startup drive"
}

public struct StorageLocation: Equatable, Sendable {
    public var volume: String
    public var container: String
    /// Free space shared by every volume in the APFS container.
    public var containerFreeBytes: UInt64
    /// Space this volume may still use; lower than the container's free space when a quota applies.
    public var volumeAvailableBytes: UInt64

    public init(volume: String, container: String, containerFreeBytes: UInt64, volumeAvailableBytes: UInt64) {
        self.volume = volume
        self.container = container
        self.containerFreeBytes = containerFreeBytes
        self.volumeAvailableBytes = volumeAvailableBytes
    }
}

public struct HostSnapshot: Equatable, Sendable {
    public var physicalCPUCount: Int
    public var physicalMemoryBytes: UInt64
    public var memoryPressure: MemoryPressure
    public var guests: GuestInventory
    /// A role without a location means its volume could not be resolved.
    public var storage: [StorageRole: StorageLocation]
    public var managedVirtualMachinesDirectory: String
    /// Swap macOS has already allocated; nil when it could not be read. Its bytes already reduced the startup volume's free space.
    public var swapUsedBytes: UInt64?

    public init(
        physicalCPUCount: Int,
        physicalMemoryBytes: UInt64,
        memoryPressure: MemoryPressure,
        guests: GuestInventory,
        storage: [StorageRole: StorageLocation],
        managedVirtualMachinesDirectory: String,
        swapUsedBytes: UInt64? = nil
    ) {
        self.physicalCPUCount = physicalCPUCount
        self.physicalMemoryBytes = physicalMemoryBytes
        self.memoryPressure = memoryPressure
        self.guests = guests
        self.storage = storage
        self.managedVirtualMachinesDirectory = managedVirtualMachinesDirectory
        self.swapUsedBytes = swapUsedBytes
    }
}

/// One start's read: the host as it is now and the guest that is about to be cloned.
public struct StartSnapshot: Equatable, Sendable {
    public var host: HostSnapshot
    public var template: GuestSpec

    public init(host: HostSnapshot, template: GuestSpec) {
        self.host = host
        self.template = template
    }
}

/// A host read that did not finish in time. It names the step, so a blocked read is reported instead of waited on forever.
public struct HostReadTimedOut: LocalizedError, Equatable, Sendable {
    public var step: String
    public var timeout: Duration
    /// True for steps that touch a volume, where macOS can stop a read behind a permission prompt.
    public var mayAwaitPermission: Bool

    public init(step: String, timeout: Duration, mayAwaitPermission: Bool) {
        self.step = step
        self.timeout = timeout
        self.mayAwaitPermission = mayAwaitPermission
    }

    public var errorDescription: String? {
        let limit = timeout.formatted(.units(allowed: [.seconds, .milliseconds], width: .abbreviated))
        let prompt = mayAwaitPermission
            ? ". macOS may be waiting for an answer to a permission prompt, such as access to files on a removable volume"
            : ""
        return "\(step) did not finish within \(limit)\(prompt)"
    }
}

public protocol HostSnapshotProvider: Sendable {
    /// Reads the host fresh, with `template` describing the guest that is about to be cloned.
    func snapshot(template: String) async throws -> StartSnapshot
    /// Reads the host alone: no guest is about to be cloned, so no template is read.
    func hostSnapshot() async throws -> HostSnapshot
    func guestSpec(template: String) async throws -> GuestSpec
}
