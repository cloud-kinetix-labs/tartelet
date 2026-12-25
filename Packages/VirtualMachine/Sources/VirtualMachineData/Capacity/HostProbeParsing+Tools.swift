import Foundation
import VirtualMachineDomain

// Tools that run guests without Apple Virtualization, so no Virtualization process shows them and each needs its own
// entry. A tool built on Apple Virtualization needs none: its guest already shows as a Virtualization process, and at
// most needs a description reader, or it would be counted twice.
extension HostProbeParsing {
    enum Tool: String, CaseIterable {
        case parallels = "Parallels"
        case vmwareFusion = "VMware Fusion"
        case virtualBox = "VirtualBox"
        case krunkit
        case orbStack = "OrbStack"
        case dockerVMM = "Docker"

        /// The program that runs one guest, never the tool's service, helper or manager window.
        var programs: [String] {
            switch self {
            case .parallels:
                ["prl_vm_app"]
            case .vmwareFusion:
                ["vmware-vmx"]
            case .virtualBox:
                ["VirtualBoxVM", "VBoxHeadless"]
            case .krunkit:
                ["krunkit"]
            case .orbStack:
                ["OrbStack Helper"]
            case .dockerVMM:
                ["com.docker.krun"]
            }
        }

        /// What tells the program's guest apart from its other jobs.
        func runsGuest(_ arguments: Substring) -> Bool {
            switch self {
            case .virtualBox:
                // Without it `VirtualBoxVM` is the manager window.
                arguments.contains(" --startvm ")
            case .orbStack:
                arguments == " vmgr" || arguments.hasPrefix(" vmgr ")
            case .parallels, .vmwareFusion, .krunkit, .dockerVMM:
                true
            }
        }
    }

    struct ToolProcess: Equatable {
        var pid: Int32
        var tool: Tool
        /// Everything after the program. Parsed only, never logged or returned.
        var arguments: String
        var processLineage: [Int32] = []
    }

    /// A guest read from a tool's own files or arguments.
    struct ToolGuest: Equatable {
        var spec: GuestSpec
        var name: String?

        /// A name from a tool's file is held to the same rule as QEMU's before it is ever shown.
        init(spec: GuestSpec, name: String? = nil) {
            self.spec = spec
            self.name = name.flatMap(HostProbeParsing.plainName)
        }
    }

    /// The arguments after `program` when the command runs it. `ps` joins arguments unquoted and a path may hold
    /// spaces, so the program is whatever ends in its name with no option and no second path before it.
    static func arguments(of command: Substring, program: String) -> Substring? {
        if command == program || command.hasPrefix(program + " ") {
            return command.dropFirst(program.count)
        }
        guard command.hasPrefix("/") else {
            return nil
        }
        var start = command.startIndex
        // Literal: a search by character costs tens of milliseconds over a whole process list.
        while let found = command.range(of: "/" + program, options: .literal, range: start ..< command.endIndex) {
            let rest = command[found.upperBound...]
            let before = command[..<found.lowerBound]
            if rest.isEmpty || rest.first == " ", !before.contains(" -"), !before.contains(" /") {
                return rest
            }
            start = found.upperBound
        }
        return nil
    }

    /// The programs named anywhere in the list: a Mac runs few of these tools, so most lines need no search at all.
    static func programs(namedIn processList: String) -> Set<String> {
        let all = Tool.allCases.flatMap(\.programs) + ["vfkit"]
        // `strstr`, not a `String` search, which costs milliseconds per name over a whole process list.
        return Set(all.filter { program in processList.withCString { strstr($0, program) != nil } })
    }

    static func toolProcess(pid: Int32, command: Substring, among named: Set<String>) -> ToolProcess? {
        for tool in Tool.allCases {
            for program in tool.programs where named.contains(program) {
                if let rest = arguments(of: command, program: program), tool.runsGuest(rest) {
                    return ToolProcess(pid: pid, tool: tool, arguments: String(rest))
                }
            }
        }
        return nil
    }

    /// The value of an option that may hold spaces: everything up to the next `--` option.
    static func value(of option: String, in arguments: String) -> String? {
        guard let found = arguments.range(of: " \(option) ") else {
            return nil
        }
        let rest = arguments[found.upperBound...]
        let value = rest.range(of: " --").map { rest[..<$0.lowerBound] } ?? rest
        return value.isEmpty ? nil : String(value)
    }

    /// The `.vmx` file VMware Fusion is given last. Its path may hold spaces, so it starts at the last ` /`.
    static func virtualMachineConfigurationPath(inVMwareArguments arguments: String) -> String? {
        guard arguments.hasSuffix(".vmx"), let start = arguments.range(of: " /", options: .backwards) else {
            return nil
        }
        return "/" + arguments[start.upperBound...]
    }

    /// Parallels' `config.pvs`, for its own hypervisor's guests and its macOS guests alike. Memory is in MiB.
    static func parallelsGuest(config data: Data, isMacOS: Bool = false) -> ToolGuest? {
        guard let document = try? XMLDocument(data: data),
              let cpus = number(document, "/ParallelsVirtualMachine/Hardware/Cpu/Number"),
              let memory = number(document, "/ParallelsVirtualMachine/Hardware/Memory/RAM") else {
            return nil
        }
        // Parallels' guest type 9 is Linux; a guest of its own hypervisor is never macOS on Apple silicon.
        let type = text(document, "/ParallelsVirtualMachine/Settings/General/OsType")
        let os: GuestOS = isMacOS ? .macOS : type == "9" ? .linux : .other
        return ToolGuest(
            spec: GuestSpec(os: os, cpuCount: cpus, memoryBytes: UInt64(memory) << 20),
            name: text(document, "/ParallelsVirtualMachine/Identification/VmName")
        )
    }

    /// A VMware `.vmx` file: `memsize` in MiB and `numvcpus`, which is absent for one CPU.
    static func vmwareGuest(configuration text: String) -> ToolGuest? {
        var values: [String: String] = [:]
        for line in text.split(whereSeparator: \.isNewline) {
            let pair = line.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            if pair.count == 2 {
                values[pair[0].lowercased()] = pair[1].trimmingCharacters(in: CharacterSet(charactersIn: "\""))
            }
        }
        let cpus = values["numvcpus"].map { Int($0) ?? 0 } ?? 1
        guard cpus > 0, let memory = values["memsize"].flatMap({ UInt32($0) }), memory > 0 else {
            return nil
        }
        return ToolGuest(
            spec: GuestSpec(os: system(named: values["guestos"]), cpuCount: cpus, memoryBytes: UInt64(memory) << 20),
            name: values["displayname"]
        )
    }

    /// A VirtualBox `.vbox` file. Only the machine's own hardware counts, not the copies its snapshots keep.
    static func virtualBoxGuest(settings data: Data) -> ToolGuest? {
        let machine = "/*[local-name()='VirtualBox']/*[local-name()='Machine']"
        let hardware = machine + "/*[local-name()='Hardware']"
        guard let document = try? XMLDocument(data: data),
              let memory = number(document, hardware + "/*[local-name()='Memory']/@RAMSize") else {
            return nil
        }
        let count = hardware + "/*[local-name()='CPU']/@count"
        guard let cpus = text(document, count) == nil ? 1 : number(document, count) else {
            return nil
        }
        return ToolGuest(
            spec: GuestSpec(os: system(named: text(document, machine + "/@OSType")), cpuCount: cpus, memoryBytes: UInt64(memory) << 20),
            name: text(document, machine + "/@name")
        )
    }

    /// The `--cpus` and `--memory` (MiB) that krunkit and vfkit are started with.
    static func launchOptionsSize(_ arguments: String) -> (cpus: Int, memoryBytes: UInt64)? {
        let words = arguments.split(separator: " ")
        func single(_ option: Substring) -> UInt32? {
            let indices = words.indices.filter { words[$0] == option }
            guard indices.count == 1, let index = indices.first, words.indices.contains(index + 1) else {
                return nil
            }
            return UInt32(words[index + 1]).flatMap { $0 > 0 ? $0 : nil }
        }
        guard let cpus = single("--cpus"), let memory = single("--memory") else {
            return nil
        }
        return (Int(cpus), UInt64(memory) << 20)
    }

    /// OrbStack saves a limit in `vmconfig.json` only once it has been set, so a missing one is unknown, not zero.
    static func orbStackGuest(configuration data: Data) -> ToolGuest? {
        struct Configuration: Decodable {
            let cpu: UInt32
            let memory_mib: UInt32
        }
        guard let value = try? JSONDecoder().decode(Configuration.self, from: data), value.cpu > 0, value.memory_mib > 0 else {
            return nil
        }
        return ToolGuest(
            spec: GuestSpec(os: .linux, cpuCount: Int(value.cpu), memoryBytes: UInt64(value.memory_mib) << 20),
            name: "OrbStack"
        )
    }

    /// UTM's `config.plist` for a guest on its Apple Virtualization backend; its QEMU guests are read from their
    /// arguments. A CPU count of 0 means all performance cores.
    static func utmGuest(configuration data: Data, automaticCPUCount: Int) -> ToolGuest? {
        guard let value = try? PropertyListDecoder().decode(UTMConfiguration.self, from: data),
              value.backend == "Apple", value.system.memorySize > 0 else {
            return nil
        }
        let cpus = value.system.cpuCount == 0 ? automaticCPUCount : value.system.cpuCount
        guard cpus > 0 else {
            return nil
        }
        let systems: [String: GuestOS] = ["macOS": .macOS, "Linux": .linux]
        let os = systems[value.system.boot.operatingSystem] ?? .other
        return ToolGuest(
            spec: GuestSpec(os: os, cpuCount: cpus, memoryBytes: UInt64(value.system.memorySize) << 20),
            name: value.information?.name
        )
    }

    /// The guest vfkit was told to run, when its disk is in `directory`: the Virtualization process that holds the disk
    /// carries no size of its own. Disagreeing candidates give none.
    static func vfkitGuest(forDiskIn directory: String, arguments: [String]) -> ToolGuest? {
        let guests = arguments.compactMap { line -> GuestSpec? in
            let disks = line.components(separatedBy: "virtio-blk,path=").dropFirst().map { part in
                let end = [part.range(of: ","), part.range(of: " --")].compactMap { $0?.lowerBound }.min() ?? part.endIndex
                return (String(part[..<end]) as NSString).deletingLastPathComponent
            }
            guard disks.contains(directory), let size = launchOptionsSize(line) else {
                return nil
            }
            let os: GuestOS = line.contains("--bootloader macos") ? .macOS : .linux
            return GuestSpec(os: os, cpuCount: size.cpus, memoryBytes: size.memoryBytes)
        }
        guard let first = guests.first, guests.allSatisfy({ $0 == first }) else {
            return nil
        }
        return ToolGuest(spec: first, name: nil)
    }
}

/// The keys of UTM's `config.plist` that size a guest.
private struct UTMConfiguration: Decodable {
    enum CodingKeys: String, CodingKey {
        case backend = "Backend"
        case system = "System"
        case information = "Information"
    }

    let backend: String
    let system: UTMSystem
    let information: UTMInformation?
}

private struct UTMSystem: Decodable {
    enum CodingKeys: String, CodingKey {
        case cpuCount = "CPUCount"
        case memorySize = "MemorySize"
        case boot = "Boot"
    }

    let cpuCount: Int
    let memorySize: UInt32
    let boot: UTMBoot
}

private struct UTMBoot: Decodable {
    enum CodingKeys: String, CodingKey {
        case operatingSystem = "OperatingSystem"
    }

    let operatingSystem: String
}

private struct UTMInformation: Decodable {
    enum CodingKeys: String, CodingKey {
        case name = "Name"
    }

    let name: String
}

private extension HostProbeParsing {
    static func text(_ document: XMLDocument, _ path: String) -> String? {
        (try? document.nodes(forXPath: path))?.first?.stringValue
    }

    static func number(_ document: XMLDocument, _ path: String) -> Int? {
        text(document, path).flatMap { UInt32($0) }.flatMap { $0 > 0 ? Int($0) : nil }
    }

    static func system(named name: String?) -> GuestOS {
        let linux = ["linux", "ubuntu", "debian", "fedora", "redhat", "rhel", "centos", "suse", "arch", "oracle", "photon"]
        let lowercased = name?.lowercased() ?? ""
        return linux.contains { lowercased.contains($0) } && !lowercased.contains("windows") ? .linux : .other
    }
}
