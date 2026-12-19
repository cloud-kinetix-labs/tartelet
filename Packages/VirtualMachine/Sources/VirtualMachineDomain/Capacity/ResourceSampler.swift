import Foundation

/// One host reading for continuous telemetry. Nil means the metric could not be read.
public struct HostResourceReading: Equatable, Sendable {
    public var utilizationPercent: Double?
    public var idlePercent: Double?
    public var cpuPercent: Double?
    public var memoryUsedBytes: UInt64?
    public var swapUsedBytes: UInt64?
    public var diskReadBytes: UInt64?
    public var diskWriteBytes: UInt64?
    public var networkRxBytes: UInt64?
    public var networkTxBytes: UInt64?
    public var outOfMemory: Bool

    public init(
        utilizationPercent: Double? = nil,
        idlePercent: Double? = nil,
        cpuPercent: Double? = nil,
        memoryUsedBytes: UInt64? = nil,
        swapUsedBytes: UInt64? = nil,
        diskReadBytes: UInt64? = nil,
        diskWriteBytes: UInt64? = nil,
        networkRxBytes: UInt64? = nil,
        networkTxBytes: UInt64? = nil,
        outOfMemory: Bool = false
    ) {
        self.utilizationPercent = utilizationPercent
        self.idlePercent = idlePercent
        self.cpuPercent = cpuPercent
        self.memoryUsedBytes = memoryUsedBytes
        self.swapUsedBytes = swapUsedBytes
        self.diskReadBytes = diskReadBytes
        self.diskWriteBytes = diskWriteBytes
        self.networkRxBytes = networkRxBytes
        self.networkTxBytes = networkTxBytes
        self.outOfMemory = outOfMemory
    }
}

/// One runner-VM reading. Nil means the metric could not be read.
public struct VMResourceReading: Equatable, Sendable {
    public var cpuPercent: Double?
    public var memoryUsedBytes: UInt64?
    public var swapUsedBytes: UInt64?
    public var diskReadBytes: UInt64?
    public var diskWriteBytes: UInt64?
    public var networkRxBytes: UInt64?
    public var networkTxBytes: UInt64?
    public var outOfMemory: Bool
    public var vcpus: Int?
    public var memoryBytes: UInt64?

    public init(
        cpuPercent: Double? = nil,
        memoryUsedBytes: UInt64? = nil,
        swapUsedBytes: UInt64? = nil,
        diskReadBytes: UInt64? = nil,
        diskWriteBytes: UInt64? = nil,
        networkRxBytes: UInt64? = nil,
        networkTxBytes: UInt64? = nil,
        outOfMemory: Bool = false,
        vcpus: Int? = nil,
        memoryBytes: UInt64? = nil
    ) {
        self.cpuPercent = cpuPercent
        self.memoryUsedBytes = memoryUsedBytes
        self.swapUsedBytes = swapUsedBytes
        self.diskReadBytes = diskReadBytes
        self.diskWriteBytes = diskWriteBytes
        self.networkRxBytes = networkRxBytes
        self.networkTxBytes = networkTxBytes
        self.outOfMemory = outOfMemory
        self.vcpus = vcpus
        self.memoryBytes = memoryBytes
    }
}

/// Reads host and runner-VM resources. Implementations must not block a runner start.
public protocol ResourceSampler: Sendable {
    func readHost() async -> HostResourceReading
    func readVM(runner: String, pool: RunnerPool) async -> VMResourceReading
}
