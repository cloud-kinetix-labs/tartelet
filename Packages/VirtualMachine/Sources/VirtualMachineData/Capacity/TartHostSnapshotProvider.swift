import Darwin
import Foundation
import ShellDomain
import VirtualMachineDomain

enum HostSnapshotError: LocalizedError, Equatable {
    case unreadableGuest(String)
    case unknownMemoryPressure(Int32)
    case sysctlFailed(String)

    var errorDescription: String? {
        switch self {
        case let .unreadableGuest(name):
            return "Could not read the size of \(name)"
        case let .unknownMemoryPressure(level):
            return "Unknown memory pressure level \(level)"
        case let .sysctlFailed(name):
            return "Could not read \(name)"
        }
    }
}

/// Reads host capacity fresh for every start. Guests in other Tart homes are found through
/// the config file each `tart run` process holds open; any other running virtual machine
/// makes the inventory unknown rather than being counted as zero.
public struct TartHostSnapshotProvider: HostSnapshotProvider, @unchecked Sendable {
    private let homeProvider: TartHomeProvider
    private let shell: Shell
    private let startupVolumePath: String

    public init(
        homeProvider: TartHomeProvider,
        shell: Shell,
        startupVolumePath: String = "/System/Volumes/VM"
    ) {
        self.homeProvider = homeProvider
        self.shell = shell
        self.startupVolumePath = startupVolumePath
    }

    public func snapshot(template templateName: String) async throws -> StartSnapshot {
        let host = try await hostSnapshot()
        return StartSnapshot(host: host, template: try await guestSpec(named: templateName, tartHome: tartHomePath))
    }

    public func hostSnapshot() async throws -> HostSnapshot {
        let homePath = tartHomePath
        return HostSnapshot(
            physicalCPUCount: Int(try sysctlValue("hw.physicalcpu") as Int32),
            physicalMemoryBytes: try sysctlValue("hw.memsize") as UInt64,
            memoryPressure: try HostProbeParsing.memoryPressure(level: sysctlValue("kern.memorystatus_vm_pressure_level")),
            guests: await guestInventory(),
            storage: await storage(homePath: homePath),
            managedVirtualMachinesDirectory: (homePath as NSString).appendingPathComponent("vms"),
            swapUsedBytes: swapUsedBytes()
        )
    }

    public func guestSpec(template templateName: String) async throws -> GuestSpec {
        try await guestSpec(named: templateName, tartHome: tartHomePath)
    }
}

private extension TartHostSnapshotProvider {
    var tartHomePath: String {
        let home = homeProvider.homeFolderURL ?? FileManager.default.homeDirectoryForCurrentUser.appending(component: ".tart")
        return home.path(percentEncoded: false)
    }

    func swapUsedBytes() -> UInt64? {
        var usage = xsw_usage()
        var size = MemoryLayout<xsw_usage>.size
        guard sysctlbyname("vm.swapusage", &usage, &size, nil, 0) == 0 else {
            return nil
        }
        return usage.xsu_used
    }

    func guestInventory() async -> GuestInventory {
        guard let processList = try? await shell.runExecutable(atPath: "/bin/ps", withArguments: ["-axo", "pid=,ppid=,args="]) else {
            return .unknown("the process list could not be read")
        }
        let processes = HostProbeParsing.virtualMachineProcesses(processList)
        var guests: [RunningGuest] = []
        for pid in processes.tartRunProcessIDs {
            let openFiles = try? await shell.runExecutable(atPath: "/usr/sbin/lsof", withArguments: ["-a", "-p", "\(pid)", "-Fn"])
            guard let vmDirectory = openFiles.flatMap(HostProbeParsing.virtualMachineDirectory),
                  let spec = try? await guestSpec(
                    named: (vmDirectory as NSString).lastPathComponent,
                    tartHome: ((vmDirectory as NSString).deletingLastPathComponent as NSString).deletingLastPathComponent
                  ) else {
                return .unknown("Tart process \(pid) could not be matched to a virtual machine")
            }
            guests.append(RunningGuest(
                vmDirectory: vmDirectory,
                spec: spec,
                writtenBytes: HostProbeParsing.writtenBytes(inVirtualMachineDirectory: vmDirectory)
            ))
        }
        return HostProbeParsing.inventory(
            tartGuests: guests,
            virtualizationProcessCount: processes.virtualizationProcessCount,
            otherGuests: processes.otherGuests,
            unreadableProcessIDs: processes.unreadableProcessIDs
        )
    }

    func guestSpec(named name: String, tartHome: String) async throws -> GuestSpec {
        let tartPath = try TartLocator(shell: shell).locate()
        let output = try await shell.runExecutable(
            atPath: tartPath,
            withArguments: ["get", name, "--format", "json"],
            environment: ["TART_HOME": tartHome]
        )
        guard let spec = HostProbeParsing.guestSpec(fromTartGet: Data(output.utf8)) else {
            throw HostSnapshotError.unreadableGuest(name)
        }
        return spec
    }

    func storage(homePath: String) async -> [StorageRole: StorageLocation] {
        guard FileManager.default.fileExists(atPath: homePath) else {
            return [:]
        }
        let paths: [StorageRole: String] = [
            .virtualMachines: (homePath as NSString).appendingPathComponent("vms"),
            .cache: (homePath as NSString).appendingPathComponent("cache"),
            .startup: startupVolumePath
        ]
        var storage: [StorageRole: StorageLocation] = [:]
        for (role, path) in paths {
            // The Tart home's subfolders may not exist yet; they live on the home's volume.
            let resolvedPath = role == .startup || FileManager.default.fileExists(atPath: path) ? path : homePath
            storage[role] = await storageLocation(atPath: resolvedPath)
        }
        return storage
    }

    func storageLocation(atPath path: String) async -> StorageLocation? {
        var stats = statfs()
        guard statfs(path, &stats) == 0 else {
            return nil
        }
        let mountPoint = withUnsafeBytes(of: stats.f_mntonname) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        let volumeAvailable = UInt64(stats.f_bavail) * UInt64(stats.f_bsize)
        guard let info = try? await shell.runExecutable(atPath: "/usr/sbin/diskutil", withArguments: ["info", "-plist", mountPoint]) else {
            return nil
        }
        return HostProbeParsing.storageLocation(diskutilInfo: Data(info.utf8), volumeAvailableBytes: volumeAvailable)
    }

    func sysctlValue<Value: FixedWidthInteger>(_ name: String) throws -> Value {
        var value: Value = 0
        var size = MemoryLayout<Value>.size
        guard sysctlbyname(name, &value, &size, nil, 0) == 0 else {
            throw HostSnapshotError.sysctlFailed(name)
        }
        return value
    }
}

/// One machine in `tart get --format json`.
private struct TartGet: Decodable {
    enum CodingKeys: String, CodingKey {
        case os = "OS"
        case cpu = "CPU"
        case memory = "Memory"
    }

    let os: String
    let cpu: Int
    let memory: UInt64
}

enum HostProbeParsing {
    static func memoryPressure(level: Int32) throws -> MemoryPressure {
        switch level {
        case 1:
            return .normal
        case 2:
            return .warning
        case 4:
            return .critical
        default:
            throw HostSnapshotError.unknownMemoryPressure(level)
        }
    }

    static func guestSpec(fromTartGet data: Data) -> GuestSpec? {
        guard let value = try? JSONDecoder().decode(TartGet.self, from: data), let os = GuestOS(rawValue: value.os) else {
            return nil
        }
        return GuestSpec(os: os, cpuCount: value.cpu, memoryBytes: value.memory << 20)
    }

    struct VirtualMachineProcesses: Equatable {
        var tartRunProcessIDs: [Int32] = []
        var virtualizationProcessCount = 0
        /// QEMU guests, read from the CPU and memory options they were started with.
        var otherGuests: [RunningGuest] = []
        /// QEMU processes whose CPU or memory could not be read with confidence.
        var unreadableProcessIDs: [Int32] = []
    }

    /// Reads `ps -axo pid=,ppid=,args=`. Arguments are only parsed here, never logged or returned.
    static func virtualMachineProcesses(_ processList: String) -> VirtualMachineProcesses {
        var result = VirtualMachineProcesses()
        struct QEMUProcess {
            let pid: Int32
            let parent: Int32
            let spec: GuestSpec?
            let name: String?
        }
        var qemuProcesses: [QEMUProcess] = []
        for line in processList.split(separator: "\n") {
            let fields = line.split(separator: " ", maxSplits: 2)
            guard fields.count == 3, let pid = Int32(fields[0]), let parent = Int32(fields[1]) else {
                continue
            }
            let arguments = fields[2].split(separator: " ")
            if arguments.first?.hasSuffix("/com.apple.Virtualization.VirtualMachine") == true {
                result.virtualizationProcessCount += 1
            } else if arguments.count > 1, arguments[0].hasSuffix("/tart"), arguments[1] == "run" {
                result.tartRunProcessIDs.append(pid)
            } else if isQEMU(arguments) {
                qemuProcesses.append(QEMUProcess(pid: pid, parent: parent, spec: qemuGuestSpec(arguments), name: qemuDisplayName(arguments)))
            }
        }
        // A launcher that stays the parent of its QEMU process repeats the same arguments; count the child only.
        let qemuParents = Set(qemuProcesses.map(\.parent))
        for process in qemuProcesses where !qemuParents.contains(process.pid) {
            if let spec = process.spec {
                result.otherGuests.append(RunningGuest(vmDirectory: "process \(process.pid)", spec: spec, displayName: process.name))
            } else {
                result.unreadableProcessIDs.append(process.pid)
            }
        }
        return result
    }

    /// Bytes held only by this guest's files, not shared with the template it was cloned from (APFS private size).
    /// Nil when any file cannot be measured, so the full write budget stays charged.
    static func writtenBytes(inVirtualMachineDirectory path: String) -> UInt64? {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: path) else {
            return nil
        }
        var total: UInt64 = 0
        for name in names {
            var list = attrlist()
            list.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
            list.forkattr = attrgroup_t(ATTR_CMNEXT_PRIVATESIZE)
            // The kernel packs a 4-byte length followed by the 8-byte off_t.
            var buffer = [UInt8](repeating: 0, count: 16)
            let options = UInt32(FSOPT_ATTR_CMN_EXTENDED | FSOPT_NOFOLLOW)
            let status = getattrlist((path as NSString).appendingPathComponent(name), &list, &buffer, buffer.count, options)
            let privateSize = buffer.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 4, as: Int64.self) }
            guard status == 0, privateSize >= 0 else {
                return nil
            }
            total += UInt64(privateSize)
        }
        return total
    }

    static func virtualMachineDirectory(fromLsof output: String) -> String? {
        output.split(separator: "\n")
            .first { $0.hasPrefix("n/") && $0.hasSuffix("/config.json") && $0.contains("/vms/") }
            .map { (String($0.dropFirst()) as NSString).deletingLastPathComponent }
    }

    static func inventory(
        tartGuests: [RunningGuest],
        virtualizationProcessCount: Int,
        otherGuests: [RunningGuest],
        unreadableProcessIDs: [Int32]
    ) -> GuestInventory {
        // QEMU does not use Virtualization.framework, so only Tart guests account for its processes.
        guard virtualizationProcessCount <= tartGuests.count else {
            let unseen = virtualizationProcessCount - tartGuests.count
            return .unknown("\(unseen) virtual machine(s) are running outside Tart")
        }
        if let pid = unreadableProcessIDs.first {
            return .unknown("the CPU and memory of the QEMU virtual machine in process \(pid) could not be read")
        }
        return .known(tartGuests + otherGuests)
    }

    static func storageLocation(diskutilInfo data: Data, volumeAvailableBytes: UInt64) -> StorageLocation? {
        guard let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let volume = info["DeviceIdentifier"] as? String else {
            return nil
        }
        let container = info["APFSContainerReference"] as? String ?? volume
        let containerFree = (info["APFSContainerFree"] as? NSNumber)?.uint64Value ?? volumeAvailableBytes
        return StorageLocation(
            volume: volume,
            container: container,
            containerFreeBytes: containerFree,
            volumeAvailableBytes: min(volumeAvailableBytes, containerFree)
        )
    }
}
