import Foundation

/// A starting split of one Mac between the roles of the VM layout, and the pool counts and tuning limits that go with it.
/// Pure: the app reads the host, the pools and the history into an `Input`, and `recommend` answers without changing anything.
public enum VMSizing {
    public enum Pressure: String, Sendable {
        case normal
        case warning
        case critical
    }

    public struct Size: Equatable, Sendable {
        public var vcpus: Int
        public var memoryBytes: UInt64

        public init(vcpus: Int, memoryBytes: UInt64) {
            self.vcpus = vcpus
            self.memoryBytes = memoryBytes
        }

        var memoryGiB: Int {
            Int(memoryBytes >> 30)
        }
    }

    public struct Host: Equatable, Sendable {
        public var cpus: Int
        public var memoryBytes: UInt64
        public var pressure: Pressure
        public var swapUsedBytes: UInt64?
        public var cpuOvercommit: Int
        public var cpuReserve: Int
        public var memoryReserveBytes: UInt64
        public var macOSGuestLimit: Int

        public init(
            cpus: Int, memoryBytes: UInt64, pressure: Pressure = .normal, swapUsedBytes: UInt64? = nil, cpuOvercommit: Int = 1,
            cpuReserve: Int = 4, memoryReserveBytes: UInt64 = 12 << 30, macOSGuestLimit: Int = VMLayout.macOSGuestLimit
        ) {
            self.cpus = cpus
            self.memoryBytes = memoryBytes
            self.pressure = pressure
            self.swapUsedBytes = swapUsedBytes
            self.cpuOvercommit = cpuOvercommit
            self.cpuReserve = cpuReserve
            self.memoryReserveBytes = memoryReserveBytes
            self.macOSGuestLimit = macOSGuestLimit
        }
    }

    /// A guest running now.
    public struct Guest: Equatable, Sendable {
        public var name: String
        public var guest: VMLayout.Guest
        public var size: Size
        /// A runner clone one of Tartelet's pools owns.
        public var managed: Bool
        /// Another tool's guest, which Tartelet cannot resize and which keeps its resources whatever is proposed.
        public var foreign: Bool
        /// A protected VM: never suggested to stop, and its resources and seat stay.
        public var isProtected: Bool

        public init(name: String, guest: VMLayout.Guest, size: Size, managed: Bool = false, foreign: Bool = false, isProtected: Bool = false) {
            self.name = name
            self.guest = guest
            self.size = size
            self.managed = managed
            self.foreign = foreign
            self.isProtected = isProtected
        }
    }

    public struct Pool: Equatable, Sendable {
        /// The count the pool is set to run now.
        public var configured: Int
        public var maximum: Int
        public var template: String?
        public var templateSize: Size?

        public init(configured: Int = 0, maximum: Int, template: String? = nil, templateSize: Size? = nil) {
            self.configured = configured
            self.maximum = maximum
            self.template = template
            self.templateSize = templateSize
        }
    }

    /// What a pool's finished jobs showed. Every figure is optional: a missing one is replaced by a stated default.
    public struct PoolHistory: Equatable, Sendable {
        public var jobs: Int
        public var queueWaitP90Seconds: Double?
        public var meanDurationSeconds: Double?
        /// The busiest hours' job starts per hour: the 90th percentile of the hours that had any.
        public var peakArrivalsPerHour: Double?
        public var peakMemoryP90Bytes: UInt64?
        /// The 90th percentile, across jobs, of a job's 90th-percentile CPU use in percent of one core: 280 is two and a half cores.
        public var cpuP90Percent: Double?
        public var jobSize: Size?

        public init(
            jobs: Int, queueWaitP90Seconds: Double? = nil, meanDurationSeconds: Double? = nil, peakArrivalsPerHour: Double? = nil,
            peakMemoryP90Bytes: UInt64? = nil, cpuP90Percent: Double? = nil, jobSize: Size? = nil
        ) {
            self.jobs = jobs
            self.queueWaitP90Seconds = queueWaitP90Seconds
            self.meanDurationSeconds = meanDurationSeconds
            self.peakArrivalsPerHour = peakArrivalsPerHour
            self.peakMemoryP90Bytes = peakMemoryP90Bytes
            self.cpuP90Percent = cpuP90Percent
            self.jobSize = jobSize
        }
    }

    public struct History: Equatable, Sendable {
        public var windowDays: Double
        public var pools: [VMLayout.System: PoolHistory]
        /// Mean host CPU utilization over the window, 0 to 100.
        public var meanUtilization: Double?
        /// The share of sampled time no job ran, 0 to 1.
        public var idleShare: Double?
        public var busiestHoursUTC: [Int]

        public init(
            windowDays: Double, pools: [VMLayout.System: PoolHistory], meanUtilization: Double? = nil, idleShare: Double? = nil,
            busiestHoursUTC: [Int] = []
        ) {
            self.windowDays = windowDays
            self.pools = pools
            self.meanUtilization = meanUtilization
            self.idleShare = idleShare
            self.busiestHoursUTC = busiestHoursUTC
        }
    }

    public struct Options: Equatable, Sendable {
        public var targetQueueP90Seconds: Int?
        public var devShare: Double?
        /// The stages of the project that run on the host, when it was given; the Mac keeps their CPU and memory free.
        public var hostNeeds: VMLayout.HostNeeds?

        public init(targetQueueP90Seconds: Int? = nil, devShare: Double? = nil, hostNeeds: VMLayout.HostNeeds? = nil) {
            self.targetQueueP90Seconds = targetQueueP90Seconds
            self.devShare = devShare
            self.hostNeeds = hostNeeds
        }
    }

    public struct Input: Equatable, Sendable {
        public var host: Host
        public var guests: [Guest]
        /// The machines on this Mac, as `layout check` reads them: which dev, ci and agt VMs already exist.
        public var machines: [VMLayout.Machine]
        public var staleReferences: [VMLayout.StaleReference] = []
        public var pools: [VMLayout.System: Pool]
        public var history: History?
        public var options: Options
        /// Why the running guests could not be read, when they could not; the proposal then counts none.
        public var inventoryProblem: String?

        public init(
            host: Host, guests: [Guest] = [], machines: [VMLayout.Machine] = [], pools: [VMLayout.System: Pool] = [:],
            history: History? = nil, options: Options = Options(), inventoryProblem: String? = nil
        ) {
            self.host = host
            self.guests = guests
            self.machines = machines
            self.pools = pools
            self.history = history
            self.options = options
            self.inventoryProblem = inventoryProblem
        }
    }
}

/// The fixed numbers behind a proposal. Each one is reported with its reason whenever the proposal uses it.
public extension VMSizing {
    /// Guests may hold at most this percent of physical memory (and never more than physical memory less the host reserve).
    static let memoryComfortPercent = 70
    /// Under memory pressure the proposal sheds to this percent of the guest memory running now.
    static let shedPercent = 85
    static let swapAllowanceBytes: UInt64 = 8 << 30
    /// What dev may take of the usable CPU and memory once CI is sized, in percent.
    static let devSharePercentCap = 35
    static let devSharePercentCapWhenIdle = 50
    static let devSharePercentCapWhenQueued = 25
    static let idleSharePercentForLargerDev = 70
    static let devFloor = Size(vcpus: 4, memoryBytes: 16 << 30)
    /// The floor on a Mac too small for `devFloor` beside any CI.
    static let devFloorSmall = Size(vcpus: 2, memoryBytes: 8 << 30)
    static let devCeiling = Size(vcpus: 8, memoryBytes: 32 << 30)
    static let agentSize = Size(vcpus: 2, memoryBytes: 6 << 30)
    static let defaultGuest = Size(vcpus: 4, memoryBytes: 8 << 30)
    static let guestFloor: [VMLayout.System: Size] = [.mac: Size(vcpus: 2, memoryBytes: 6 << 30), .lnx: Size(vcpus: 2, memoryBytes: 4 << 30)]
    static let guestCeiling = Size(vcpus: 8, memoryBytes: 32 << 30)
    /// A guest is sized to the jobs' 90th-percentile peak plus this percent.
    static let sizingHeadroomPercent = 125
    static let linuxCountWithoutHistory = 4
    static let defaultMeanJobSeconds = 600
    static let targetQueueP90Seconds = 120
    static let minimumJobs = 20
    /// A pool gives a guest back only while its p90 queue wait is under this percent of the target.
    static let queueSlackPercent = 50
    static let dayPresetName = "day"
    static let nightPresetName = "night"
    static let ciPresetName = "ci"
}
