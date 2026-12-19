import Darwin
import Foundation
import IOKit
import VirtualMachineDomain

/// Reads host and runner-VM CPU, memory, swap, disk I/O and network I/O. A metric that cannot be read stays nil.
public final class HostResourceSampler: ResourceSampler, @unchecked Sendable {
    private let snapshots: HostSnapshotProvider
    private let lock = NSLock()
    private var previousCPU: CPUTicks?
    private var previousHostDisk: IOBytes?
    private var previousHostNetwork: IOBytes?
    private var previousVMCPU: [String: CPUTicks] = [:]
    private var previousVMDisk: [String: UInt64] = [:]

    public init(snapshots: HostSnapshotProvider) {
        self.snapshots = snapshots
    }

    public func readHost() async -> HostResourceReading {
        let cpu = cpuPercents()
        let snapshot = try? await snapshots.hostSnapshot()
        let disk = diskBytes()
        let network = networkBytes()
        let diskDelta = delta(disk, previous: previousHostDisk)
        let networkDelta = delta(network, previous: previousHostNetwork)
        lock.withLock {
            previousHostDisk = disk ?? previousHostDisk
            previousHostNetwork = network ?? previousHostNetwork
        }
        let pressure = snapshot?.memoryPressure
        return HostResourceReading(
            utilizationPercent: cpu?.used,
            idlePercent: cpu?.idle,
            cpuPercent: cpu?.used,
            memoryUsedBytes: memoryUsedBytes(),
            swapUsedBytes: snapshot?.swapUsedBytes ?? swapUsedBytes(),
            diskReadBytes: diskDelta?.read,
            diskWriteBytes: diskDelta?.write,
            networkRxBytes: networkDelta?.read,
            networkTxBytes: networkDelta?.write,
            outOfMemory: pressure == .critical
        )
    }

    public func readVM(runner: String, pool: RunnerPool) async -> VMResourceReading {
        _ = pool
        let snapshot = try? await snapshots.hostSnapshot()
        let guest = guest(named: runner, in: snapshot)
        let spec = guest?.spec
        let pid = guest?.processLineage.first
        let cpu = pid.flatMap { vmCPUPercent(runner: runner, pid: $0) }
        let memory = pid.flatMap(vmMemoryBytes)
        let written = guest?.writtenBytes
        let diskWrite: UInt64?
        if let written {
            let previous = lock.withLock { previousVMDisk[runner] }
            diskWrite = previous.map { written >= $0 ? written - $0 : written }
            lock.withLock { previousVMDisk[runner] = written }
        } else {
            diskWrite = nil
        }
        return VMResourceReading(
            cpuPercent: cpu,
            memoryUsedBytes: memory,
            swapUsedBytes: snapshot?.swapUsedBytes,
            diskReadBytes: nil,
            diskWriteBytes: diskWrite,
            networkRxBytes: nil,
            networkTxBytes: nil,
            outOfMemory: snapshot?.memoryPressure == .critical,
            vcpus: spec?.cpuCount,
            memoryBytes: spec?.memoryBytes
        )
    }
}

private extension HostResourceSampler {
    struct CPUTicks {
        var used: UInt64
        var idle: UInt64
        var total: UInt64 { used + idle }
    }

    struct IOBytes {
        var read: UInt64
        var write: UInt64
    }

    func cpuPercents() -> (used: Double, idle: Double)? {
        guard let ticks = hostCPUTicks() else {
            return nil
        }
        let previous = lock.withLock { () -> CPUTicks? in
            let stored = previousCPU
            previousCPU = ticks
            return stored
        }
        guard let previous, ticks.total > previous.total else {
            return nil
        }
        let used = ticks.used - previous.used
        let idle = ticks.idle - previous.idle
        let total = ticks.total - previous.total
        guard total > 0 else {
            return nil
        }
        return (Double(used) / Double(total) * 100, Double(idle) / Double(total) * 100)
    }

    func hostCPUTicks() -> CPUTicks? {
        var info = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info>.stride / MemoryLayout<integer_t>.stride)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { rebound in
                host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, rebound, &count)
            }
        }
        guard result == KERN_SUCCESS else {
            return nil
        }
        let user = UInt64(info.cpu_ticks.0)
        let system = UInt64(info.cpu_ticks.1)
        let idle = UInt64(info.cpu_ticks.2)
        let nice = UInt64(info.cpu_ticks.3)
        return CPUTicks(used: user + system + nice, idle: idle)
    }

    func memoryUsedBytes() -> UInt64? {
        var info = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.stride / MemoryLayout<integer_t>.stride)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { rebound in
                host_statistics64(mach_host_self(), HOST_VM_INFO64, rebound, &count)
            }
        }
        guard result == KERN_SUCCESS else {
            return nil
        }
        var pageSize: vm_size_t = 0
        guard host_page_size(mach_host_self(), &pageSize) == KERN_SUCCESS else {
            return nil
        }
        let pages = UInt64(info.active_count) + UInt64(info.wire_count) + UInt64(info.compressor_page_count)
        return pages * UInt64(pageSize)
    }

    func swapUsedBytes() -> UInt64? {
        var usage = xsw_usage()
        var size = MemoryLayout<xsw_usage>.size
        guard sysctlbyname("vm.swapusage", &usage, &size, nil, 0) == 0 else {
            return nil
        }
        return usage.xsu_used
    }

    func diskBytes() -> IOBytes? {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOBlockStorageDriver"), &iterator) == KERN_SUCCESS else {
            return nil
        }
        defer { IOObjectRelease(iterator) }
        var read: UInt64 = 0
        var write: UInt64 = 0
        var found = false
        var service = IOIteratorNext(iterator)
        while service != 0 {
            defer {
                IOObjectRelease(service)
                service = IOIteratorNext(iterator)
            }
            guard let stats = IORegistryEntryCreateCFProperty(service, "Statistics" as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? [String: Any]
            else {
                continue
            }
            if let value = stats["Bytes (Read)"] as? UInt64 {
                read += value
                found = true
            } else if let value = stats["Bytes (Read)"] as? Int {
                read += UInt64(value)
                found = true
            }
            if let value = stats["Bytes (Write)"] as? UInt64 {
                write += value
                found = true
            } else if let value = stats["Bytes (Write)"] as? Int {
                write += UInt64(value)
                found = true
            }
        }
        return found ? IOBytes(read: read, write: write) : nil
    }

    func networkBytes() -> IOBytes? {
        var addresses: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&addresses) == 0, let first = addresses else {
            return nil
        }
        defer { freeifaddrs(first) }
        var read: UInt64 = 0
        var write: UInt64 = 0
        var found = false
        var current: UnsafeMutablePointer<ifaddrs>? = first
        while let pointer = current {
            let interface = pointer.pointee
            if let addr = interface.ifa_addr, addr.pointee.sa_family == UInt8(AF_LINK),
               let data = interface.ifa_data?.assumingMemoryBound(to: if_data.self) {
                let name = String(cString: interface.ifa_name)
                if name != "lo0" {
                    read += UInt64(data.pointee.ifi_ibytes)
                    write += UInt64(data.pointee.ifi_obytes)
                    found = true
                }
            }
            current = interface.ifa_next
        }
        return found ? IOBytes(read: read, write: write) : nil
    }

    func delta(_ current: IOBytes?, previous: IOBytes?) -> IOBytes? {
        guard let current, let previous else {
            return nil
        }
        return IOBytes(
            read: current.read >= previous.read ? current.read - previous.read : current.read,
            write: current.write >= previous.write ? current.write - previous.write : current.write
        )
    }

    func guest(named runner: String, in snapshot: HostSnapshot?) -> RunningGuest? {
        guard case let .known(guests) = snapshot?.guests else {
            return nil
        }
        return guests.first { guest in
            (guest.vmDirectory as NSString).lastPathComponent == runner || guest.displayName == runner
        }
    }

    func vmCPUPercent(runner: String, pid: Int32) -> Double? {
        var info = proc_taskinfo()
        let size = Int32(MemoryLayout<proc_taskinfo>.stride)
        let read = proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &info, size)
        guard read == size else {
            return nil
        }
        let ticks = CPUTicks(used: info.pti_total_user + info.pti_total_system, idle: 0)
        let previous = lock.withLock { () -> CPUTicks? in
            let stored = previousVMCPU[runner]
            previousVMCPU[runner] = ticks
            return stored
        }
        guard let previous, ticks.used >= previous.used else {
            return nil
        }
        // Nanoseconds of CPU time since the last sample, scaled by the documented interval when known.
        let delta = ticks.used - previous.used
        return min(100 * Double(ProcessInfo.processInfo.processorCount), Double(delta) / 1_000_000_000 * 100 / TelemetryFallback.interval)
    }

    func vmMemoryBytes(_ pid: Int32) -> UInt64? {
        var info = proc_taskinfo()
        let size = Int32(MemoryLayout<proc_taskinfo>.stride)
        let read = proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &info, size)
        guard read == size else {
            return nil
        }
        return info.pti_resident_size
    }
}

private enum TelemetryFallback {
    static let interval = 5.0
}
