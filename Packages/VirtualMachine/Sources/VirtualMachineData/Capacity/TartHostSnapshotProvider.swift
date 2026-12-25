import Darwin
import Foundation
import ShellDomain
import VirtualMachineDomain

enum HostSnapshotError: LocalizedError, Equatable {
    case unreadableGuest(String)
    case unknownMemoryPressure(Int32)
    case sysctlFailed(String)
    case unmatchedProcess(Int32)

    var errorDescription: String? {
        switch self {
        case let .unreadableGuest(name):
            return "Could not read the size of \(name)"
        case let .unknownMemoryPressure(level):
            return "Unknown memory pressure level \(level)"
        case let .sysctlFailed(name):
            return "Could not read \(name)"
        case let .unmatchedProcess(pid):
            return "Tart process \(pid) could not be matched to a virtual machine"
        }
    }
}

/// Reads host capacity fresh for every start. Guests in other Tart homes are found through
/// the config file each `tart run` process holds open; other Apple Virtualization guests (Lume)
/// through the folder their Virtualization process holds open; guests of other hypervisors through
/// the process that runs them. Only the process list, open files and the guests' own files are read:
/// no tool's command line or service is asked. A guest whose size cannot be read
/// makes the inventory unknown rather than being counted as zero. Every read is bounded, so a
/// command stuck behind a macOS prompt is reported by name instead of waited on.
public struct TartHostSnapshotProvider: HostSnapshotProvider, @unchecked Sendable {
    private let homeProvider: TartHomeProvider
    private let shell: Shell
    private let startupVolumePath: String
    private let tartPath: String?
    private let readTimeout: Duration
    private let userHomePath: String
    var executableOfProcess: @Sendable (Int32) -> HostProbeParsing.Executable = { HostProbeParsing.executable(of: $0) }

    public init(
        homeProvider: TartHomeProvider,
        shell: Shell,
        startupVolumePath: String = "/System/Volumes/VM",
        tartPath: String? = nil,
        readTimeout: Duration = .seconds(20),
        userHomePath: String = FileManager.default.homeDirectoryForCurrentUser.path(percentEncoded: false)
    ) {
        self.homeProvider = homeProvider
        self.shell = shell
        self.startupVolumePath = startupVolumePath
        self.tartPath = tartPath
        self.readTimeout = readTimeout
        self.userHomePath = userHomePath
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
            storage: try await storage(homePath: homePath),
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

    func bounded<Value>(
        _ step: String,
        mayAwaitPermission: Bool,
        _ operation: @escaping () async throws -> Value
    ) async throws -> Value {
        try await boundedRead(
            HostReadTimedOut(step: step, timeout: readTimeout, mayAwaitPermission: mayAwaitPermission),
            operation
        )
    }

    func fileRead<Value>(_ step: String, _ body: @escaping () -> Value) async throws -> Value {
        try await boundedFileRead(HostReadTimedOut(step: step, timeout: readTimeout, mayAwaitPermission: true), body)
    }

    func run(_ step: String, _ executable: String, _ arguments: [String], environment: [String: String] = [:]) async throws -> String {
        try await bounded(step, mayAwaitPermission: executable != "/bin/ps") {
            try await shell.runExecutable(atPath: executable, withArguments: arguments, environment: environment)
        }
    }

    /// The timeout when a read timed out, otherwise the fallback, so a hold says which step stopped.
    func reason(_ error: Error, otherwise fallback: String) -> String {
        (error as? HostReadTimedOut)?.localizedDescription ?? fallback
    }

    func guestInventory() async -> GuestInventory {
        let processList: String
        do {
            processList = try await run("ps", "/bin/ps", ["-axo", "pid=,ppid=,args="])
        } catch {
            return .unknown(reason(error, otherwise: "the process list could not be read"))
        }
        let processes = HostProbeParsing.virtualMachineProcesses(processList, executable: executableOfProcess)
        let guests: [RunningGuest]
        do {
            guests = try await concurrently(processes.tartRunProcessIDs) { try await self.tartGuest(processID: $0) }
        } catch {
            return .unknown(error.localizedDescription)
        }
        let virtualizationProcesses: [HostProbeParsing.VirtualizationProcess]
        // Every process is tied to its guest's folder: a Tart guest still starting has no process yet,
        // so equal counts do not mean Tart accounts for them all.
        do {
            virtualizationProcesses = try await concurrently(processes.virtualizationProcessIDs) { pid in
                try await self.identified(
                    HostProbeParsing.VirtualizationProcess(pid: pid, directory: nil, spec: nil),
                    vfkitArguments: processes.vfkitArguments
                )
            }
        } catch {
            return .unknown(reason(error, otherwise: "the Virtualization processes could not be read"))
        }
        var otherGuests = processes.otherGuests
        var unreadable = processes.unreadable
        do {
            let found = try await concurrently(processes.toolProcesses) { try await self.toolGuest($0) }
            for (process, guest) in zip(processes.toolProcesses, found) {
                if let guest {
                    otherGuests.append(guest)
                } else {
                    unreadable.append(HostProbeParsing.UnreadableProcess(pid: process.pid, tool: process.tool.rawValue))
                }
            }
        } catch {
            return .unknown(reason(error, otherwise: "the virtual machine processes could not be read"))
        }
        return HostProbeParsing.inventory(
            tartGuests: guests,
            virtualizationProcesses: virtualizationProcesses,
            otherGuests: otherGuests,
            unreadable: unreadable
        )
    }

    /// The guest a tool's process runs, sized from that tool's own files or arguments; nil when it cannot be read.
    func toolGuest(_ process: HostProbeParsing.ToolProcess) async throws -> RunningGuest? {
        let guest: HostProbeParsing.ToolGuest?
        var directory = "process \(process.pid)"
        switch process.tool {
        case .parallels:
            var found: HostProbeParsing.ToolGuest?
            for bundle in HostProbeParsing.values(of: "--log-dir", in: process.arguments) {
                directory = bundle
                let config = (bundle as NSString).appendingPathComponent("config.pvs")
                found = try await settings(at: config).flatMap { HostProbeParsing.parallelsGuest(config: $0) }
                if found != nil {
                    break
                }
            }
            guest = found
        case .vmwareFusion:
            guard let path = HostProbeParsing.virtualMachineConfigurationPath(inVMwareArguments: process.arguments) else {
                return nil
            }
            directory = (path as NSString).deletingLastPathComponent
            guest = try await settings(at: path)
                .flatMap { String(data: $0, encoding: .utf8) }
                .flatMap { HostProbeParsing.vmwareGuest(configuration: $0) }
        case .virtualBox:
            guard let file = try await virtualBoxSettingsPath(processID: process.pid) else {
                return nil
            }
            directory = (file as NSString).deletingLastPathComponent
            guest = try await settings(at: file).flatMap { HostProbeParsing.virtualBoxGuest(settings: $0) }
        case .krunkit:
            guest = HostProbeParsing.launchOptionsSize(process.arguments).map { size in
                // krunkit boots whatever its disk holds, so the system is not told. It cannot be macOS.
                HostProbeParsing.ToolGuest(spec: GuestSpec(os: .other, cpuCount: size.cpus, memoryBytes: size.memoryBytes))
            }
        case .orbStack:
            let path = (userHomePath as NSString).appendingPathComponent(".orbstack/vmconfig.json")
            guest = try await settings(at: path).flatMap { HostProbeParsing.orbStackGuest(configuration: $0) }
        case .dockerVMM:
            // Its limits are in another app's container, which macOS guards with a prompt.
            guest = nil
        }
        return guest.map { read in
            RunningGuest(vmDirectory: directory, spec: read.spec, displayName: read.name, processLineage: process.processLineage)
        }
    }

    /// The `.vbox` file beside the log a VirtualBox guest's process writes.
    func virtualBoxSettingsPath(processID pid: Int32) async throws -> String? {
        let openFiles: String
        do {
            openFiles = try await run("lsof for VirtualBox process \(pid)", "/usr/sbin/lsof", ["-a", "-p", "\(pid)", "-Fn"])
        } catch let timedOut as HostReadTimedOut {
            throw timedOut
        } catch {
            return nil
        }
        let suffix = "/Logs/VBox.log"
        guard let log = openFiles.split(separator: "\n").first(where: { $0.hasPrefix("n/") && $0.hasSuffix(suffix) }) else {
            return nil
        }
        let folder = String(log.dropFirst().dropLast(suffix.count))
        guard !HostProbeParsing.mayPrompt(reading: folder + "/", home: userHomePath) else {
            return nil
        }
        return try await fileRead("Reading \(folder)") {
            (try? FileManager.default.contentsOfDirectory(atPath: folder))?
                .first { $0.hasSuffix(".vbox") }
                .map { (folder as NSString).appendingPathComponent($0) }
        }
    }

    /// A tool's own settings file, unread when reading it could raise a privacy prompt: the guest is then not sized.
    func settings(at path: String) async throws -> Data? {
        guard !HostProbeParsing.mayPrompt(reading: path, home: userHomePath) else {
            return nil
        }
        return try await contents(of: path)
    }

    func contents(of path: String) async throws -> Data? {
        try await fileRead("Reading \(path)") {
            FileManager.default.contents(atPath: path)
        }
    }

    /// Runs one read per item together, so reads that are slow but finish add up to one read's time rather than their sum,
    /// and keeps the items' order. The first failure ends the pass and is the one reported.
    func concurrently<Item: Sendable, Output: Sendable>(
        _ items: [Item],
        _ work: @escaping @Sendable (Item) async throws -> Output
    ) async throws -> [Output] {
        try await withThrowingTaskGroup(of: (Int, Output).self) { group in
            for (index, item) in items.enumerated() {
                group.addTask { (index, try await work(item)) }
            }
            var results: [(Int, Output)] = []
            for try await result in group {
                results.append(result)
            }
            return results.sorted { $0.0 < $1.0 }.map(\.1)
        }
    }

    /// The guest a `tart run` process holds open, sized by `tart get` and measured by what it has written. A read that
    /// timed out is reported as such; anything else makes the process one that could not be matched.
    func tartGuest(processID pid: Int32) async throws -> RunningGuest {
        do {
            let openFiles = try await run("lsof for Tart process \(pid)", "/usr/sbin/lsof", ["-a", "-p", "\(pid)", "-Fn"])
            guard let vmDirectory = HostProbeParsing.virtualMachineDirectory(fromLsof: openFiles) else {
                throw HostSnapshotError.unmatchedProcess(pid)
            }
            let spec = try await guestSpec(
                named: (vmDirectory as NSString).lastPathComponent,
                tartHome: ((vmDirectory as NSString).deletingLastPathComponent as NSString).deletingLastPathComponent
            )
            let written = try await fileRead("Measuring \(vmDirectory)") {
                HostProbeParsing.writtenBytes(inVirtualMachineDirectory: vmDirectory)
            }
            return RunningGuest(vmDirectory: vmDirectory, spec: spec, writtenBytes: written)
        } catch let timedOut as HostReadTimedOut {
            throw timedOut
        } catch {
            throw HostSnapshotError.unmatchedProcess(pid)
        }
    }

    /// Ties a Virtualization process to the folder of the disk it holds and reads the size from what describes that
    /// guest: the arguments of a vfkit that names the disk, or a file beside it (`config.json` from Tart and Lume,
    /// `lima.yaml`, a launch description, Parallels' `config.pvs`, UTM's `config.plist`). A process or description that
    /// cannot be read keeps a nil field.
    func identified(
        _ unidentified: HostProbeParsing.VirtualizationProcess, vfkitArguments: [String]
    ) async throws -> HostProbeParsing.VirtualizationProcess {
        var process = unidentified
        let openFiles: String?
        do {
            openFiles = try await run(
                "lsof for Virtualization process \(process.pid)",
                "/usr/sbin/lsof",
                ["-a", "-p", "\(process.pid)", "-Ffns"]
            )
        } catch let timedOut as HostReadTimedOut {
            throw timedOut
        } catch {
            openFiles = nil
        }
        let directories = openFiles.map { HostProbeParsing.virtualizationDirectories(fromLsof: $0) } ?? []
        process.directory = directories.first
        for directory in directories {
            var guest = HostProbeParsing.vfkitGuest(forDiskIn: directory, arguments: vfkitArguments)
            if guest == nil {
                guest = try await describedGuest(inDirectory: directory)
            }
            if let guest {
                process.directory = directory
                process.spec = guest.spec
                process.name = guest.name
                break
            }
        }
        return process
    }

    func describedGuest(inDirectory directory: String) async throws -> HostProbeParsing.ToolGuest? {
        // UTM and Docker keep their guests in their own containers, where a read can raise a privacy prompt.
        guard !HostProbeParsing.isInAppContainer(directory + "/") else {
            return nil
        }
        var performanceCores = 0
        if HostProbeParsing.isUTMDiskFolder(directory) {
            performanceCores = Int((try? sysctlValue("hw.perflevel0.physicalcpu") as Int32) ?? 0)
        }
        for (file, read) in HostProbeParsing.guestDescriptions(inDirectory: directory, automaticCPUCount: performanceCores) {
            let path = (directory as NSString).appendingPathComponent(file)
            // Only the files of tools read before this one existed are read wherever they are.
            let data = ["config.pvs", "../config.plist"].contains(file) ? try await settings(at: path) : try await contents(of: path)
            if var guest = data.flatMap(read) {
                // UTM's disk folder is always `Data`, so its bundle stands in for a name that cannot be shown.
                if guest.name == nil, HostProbeParsing.isUTMDiskFolder(directory) {
                    let bundle = (directory as NSString).deletingLastPathComponent as NSString
                    guest.name = HostProbeParsing.plainName((bundle.lastPathComponent as NSString).deletingPathExtension)
                }
                return guest
            }
        }
        return nil
    }

    func guestSpec(named name: String, tartHome: String) async throws -> GuestSpec {
        let tartPath = try tartPath ?? TartLocator(shell: shell).locate()
        let output = try await run("tart get \(name)", tartPath, ["get", name, "--format", "json"], environment: ["TART_HOME": tartHome])
        guard let spec = HostProbeParsing.guestSpec(fromTartGet: Data(output.utf8)) else {
            throw HostSnapshotError.unreadableGuest(name)
        }
        return spec
    }

    func storage(homePath: String) async throws -> [StorageRole: StorageLocation] {
        let startupPath = startupVolumePath
        let paths = try await fileRead("Reading the Tart library \(homePath)") { () -> [StorageRole: String]? in
            let fileManager = FileManager.default
            guard fileManager.fileExists(atPath: homePath) else {
                return nil
            }
            // The Tart home's subfolders may not exist yet; they live on the home's volume.
            func existing(_ name: String) -> String {
                let path = (homePath as NSString).appendingPathComponent(name)
                return fileManager.fileExists(atPath: path) ? path : homePath
            }
            return [.virtualMachines: existing("vms"), .cache: existing("cache"), .startup: startupPath]
        }
        var storage: [StorageRole: StorageLocation] = [:]
        for (role, path) in paths ?? [:] {
            storage[role] = try await storageLocation(atPath: path)
        }
        return storage
    }

    /// Nil when the volume cannot be resolved; throws only when a read timed out.
    func storageLocation(atPath path: String) async throws -> StorageLocation? {
        let volume = try await fileRead("Reading free space of \(path)") { () -> (String, UInt64)? in
            var stats = statfs()
            guard statfs(path, &stats) == 0 else {
                return nil
            }
            let mountPoint = withUnsafeBytes(of: stats.f_mntonname) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            return (mountPoint, UInt64(stats.f_bavail) * UInt64(stats.f_bsize))
        }
        guard let (mountPoint, volumeAvailable) = volume else {
            return nil
        }
        let info: String
        do {
            info = try await run("diskutil info \(mountPoint)", "/usr/sbin/diskutil", ["info", "-plist", mountPoint])
        } catch let timedOut as HostReadTimedOut {
            throw timedOut
        } catch {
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
        var virtualizationProcessIDs: [Int32] = []
        /// QEMU guests, read from the CPU and memory options they were started with.
        var otherGuests: [RunningGuest] = []
        /// QEMU processes whose CPU or memory could not be read with confidence.
        var unreadable: [UnreadableProcess] = []
        /// Guests of other hypervisors, which the provider sizes from their tools' files.
        var toolProcesses: [ToolProcess] = []
        /// vfkit's arguments, which size the Virtualization process that holds its disk.
        var vfkitArguments: [String] = []
    }

    /// Reads `ps -axo pid=,ppid=,args=`. Arguments are only parsed here, never logged or returned.
    static func virtualMachineProcesses(
        _ processList: String, executable: (Int32) -> Executable = { _ in .unknown }
    ) -> VirtualMachineProcesses {
        var result = VirtualMachineProcesses()
        struct QEMUProcess {
            let pid: Int32
            let parent: Int32
            let spec: GuestSpec?
            let name: String?
        }
        var qemuProcesses: [QEMUProcess] = []
        var parents: [Int32: Int32] = [:]
        var tools: [(parent: Int32, process: ToolProcess)] = []
        let named = programs(namedIn: processList)
        for line in processList.split(separator: "\n") {
            let fields = line.split(separator: " ", maxSplits: 2)
            guard fields.count == 3, let pid = Int32(fields[0]), let parent = Int32(fields[1]) else {
                continue
            }
            parents[pid] = parent
            let arguments = fields[2].split(separator: " ")
            if arguments.first?.hasSuffix("/com.apple.Virtualization.VirtualMachine") == true {
                result.virtualizationProcessIDs.append(pid)
            } else if arguments.count > 1, arguments[0].hasSuffix("/tart"), arguments[1] == "run" {
                result.tartRunProcessIDs.append(pid)
            } else if named.contains("vfkit"), fields[2].contains("vfkit"),
                      let rest = self.arguments(of: fields[2].drop { $0 == " " }, program: "vfkit", executable: executable(pid)) {
                result.vfkitArguments.append(String(rest))
            } else if !named.isEmpty,
                      let process = toolProcess(pid: pid, command: fields[2].drop { $0 == " " }, among: named, executable: executable) {
                tools.append((parent, process))
            } else if isQEMU(arguments) {
                qemuProcesses.append(QEMUProcess(pid: pid, parent: parent, spec: qemuGuestSpec(arguments), name: qemuDisplayName(arguments)))
            }
        }
        // A launcher that stays the parent of its QEMU process repeats the same arguments; count the child only.
        let qemuParents = Set(qemuProcesses.map(\.parent))
        for process in qemuProcesses where !qemuParents.contains(process.pid) {
            if let spec = process.spec {
                result.otherGuests.append(RunningGuest(
                    vmDirectory: "process \(process.pid)", spec: spec, displayName: process.name,
                    processLineage: [process.pid] + ancestors(of: process.pid, parents: parents)
                ))
            } else {
                result.unreadable.append(UnreadableProcess(pid: process.pid, tool: "QEMU"))
            }
        }
        // As with QEMU, a program that stays the parent of its own copy runs one guest.
        for (_, process) in tools where !tools.contains(where: { $0.parent == process.pid && $0.process.tool == process.tool }) {
            var process = process
            process.processLineage = [process.pid] + ancestors(of: process.pid, parents: parents)
            result.toolProcesses.append(process)
        }
        return result
    }

    /// The processes that started `pid`, nearest first, stopping before the system's own process 1 and at any loop.
    static func ancestors(of pid: Int32, parents: [Int32: Int32]) -> [Int32] {
        var chain: [Int32] = []
        var next = parents[pid]
        while let current = next, current > 1, current != pid, !chain.contains(current), chain.count < 64 {
            chain.append(current)
            next = parents[current]
        }
        return chain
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
