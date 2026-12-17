import Foundation
import VirtualMachineDomain

/// What one capacity check saw: host-wide pressure and swap, and how much each pool's running
/// managed clones had written. Taken only from snapshots admission already reads before a start,
/// so it is a sample at starts, never a continuous measurement.
public struct ResourceSample: Equatable, Sendable {
    public var pressure: MemoryPressure
    public var swapUsedBytes: UInt64?
    /// The largest single clone's writes per pool, among clones that were measured.
    public var cloneGrowthBytes: [RunnerPool: UInt64]
    public var unmeasuredClones: Int

    public init(pressure: MemoryPressure, swapUsedBytes: UInt64?, cloneGrowthBytes: [RunnerPool: UInt64], unmeasuredClones: Int) {
        self.pressure = pressure
        self.swapUsedBytes = swapUsedBytes
        self.cloneGrowthBytes = cloneGrowthBytes
        self.unmeasuredClones = unmeasuredClones
    }

    /// `excluding` names directories of persistent manual machines, which share the runner library but are not clones.
    public init(_ snapshot: HostSnapshot, excluding manualDirectories: Set<String> = []) {
        var growth: [RunnerPool: UInt64] = [:]
        var unmeasured = 0
        if case let .known(guests) = snapshot.guests {
            let prefix = snapshot.managedVirtualMachinesDirectory + "/"
            for guest in guests where guest.vmDirectory.hasPrefix(prefix) && !manualDirectories.contains(guest.vmDirectory) {
                guard let pool = RunnerPool(guest.spec.os) else {
                    continue
                }
                guard let written = guest.writtenBytes else {
                    unmeasured += 1
                    continue
                }
                growth[pool] = max(growth[pool] ?? 0, written)
            }
        }
        self.init(pressure: snapshot.memoryPressure, swapUsedBytes: snapshot.swapUsedBytes, cloneGrowthBytes: growth, unmeasuredClones: unmeasured)
    }
}

/// The highest values seen in one clock hour. Keeps 28 days of samples to at most 672 small entries.
public struct ResourceHour: Codable, Equatable, Sendable {
    public let hour: Date
    public private(set) var samples = 0
    public private(set) var first: Date
    public private(set) var last: Date
    public private(set) var worstPressure: MemoryPressure = .normal
    public private(set) var swapPeakBytes: UInt64?
    public private(set) var swapUnreadSamples = 0
    /// Keyed by pool raw value so the saved file is stable.
    private var cloneGrowthPeaks: [String: UInt64] = [:]
    public private(set) var unmeasuredClones = 0

    public var cloneGrowthPeakBytes: [RunnerPool: UInt64] {
        Dictionary(uniqueKeysWithValues: cloneGrowthPeaks.compactMap { key, value in RunnerPool(rawValue: key).map { ($0, value) } })
    }

    init(hour: Date, at date: Date) {
        self.hour = hour
        first = date
        last = date
    }

    static func start(of date: Date) -> Date {
        Date(timeIntervalSince1970: (date.timeIntervalSince1970 / 3600).rounded(.down) * 3600)
    }

    func hasSamePeaks(as other: ResourceHour) -> Bool {
        (worstPressure, swapPeakBytes, cloneGrowthPeaks) == (other.worstPressure, other.swapPeakBytes, other.cloneGrowthPeaks)
    }

    mutating func add(_ sample: ResourceSample, at date: Date) {
        samples += 1
        first = min(first, date)
        last = max(last, date)
        if sample.pressure.severity > worstPressure.severity {
            worstPressure = sample.pressure
        }
        if let swap = sample.swapUsedBytes {
            swapPeakBytes = max(swapPeakBytes ?? 0, swap)
        } else {
            swapUnreadSamples += 1
        }
        for (pool, bytes) in sample.cloneGrowthBytes {
            cloneGrowthPeaks[pool.rawValue] = max(cloneGrowthPeaks[pool.rawValue] ?? 0, bytes)
        }
        unmeasuredClones += sample.unmeasuredClones
    }
}

/// The highest pressure, swap and clone growth among the samples in a period. Sampled at starts,
/// so a peak between two starts is missed: these are lower bounds, not complete peaks.
public struct ResourcePeaks: Equatable, Sendable {
    public private(set) var samples = 0
    public private(set) var first: Date
    public private(set) var last: Date
    public private(set) var worstPressure: MemoryPressure = .normal
    public private(set) var swapPeakBytes: UInt64?
    public private(set) var swapUnreadSamples = 0
    public private(set) var cloneGrowthPeakBytes: [RunnerPool: UInt64] = [:]
    public private(set) var unmeasuredClones = 0

    init?(_ hours: [ResourceHour], within span: DateInterval) {
        let included = hours.filter { $0.last >= span.start && $0.first <= span.end }
        guard let earliest = included.map(\.first).min(), let latest = included.map(\.last).max() else {
            return nil
        }
        first = earliest
        last = latest
        for hour in included {
            samples += hour.samples
            if hour.worstPressure.severity > worstPressure.severity {
                worstPressure = hour.worstPressure
            }
            if let swap = hour.swapPeakBytes {
                swapPeakBytes = max(swapPeakBytes ?? 0, swap)
            }
            swapUnreadSamples += hour.swapUnreadSamples
            for (pool, bytes) in hour.cloneGrowthPeakBytes {
                cloneGrowthPeakBytes[pool] = max(cloneGrowthPeakBytes[pool] ?? 0, bytes)
            }
            unmeasuredClones += hour.unmeasuredClones
        }
    }
}

extension MemoryPressure {
    var severity: Int {
        switch self {
        case .normal:
            0
        case .warning:
            1
        case .critical:
            2
        }
    }
}

private extension RunnerPool {
    init?(_ os: GuestOS) {
        switch os {
        case .macOS:
            self = .macOS
        case .linux:
            self = .linux
        case .other:
            return nil
        }
    }
}
