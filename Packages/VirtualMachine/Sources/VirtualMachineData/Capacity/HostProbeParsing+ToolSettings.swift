import Foundation
import VirtualMachineDomain

/// What a tool's own settings files and launch arguments say about a guest, and which of those files may be read.
extension HostProbeParsing {
    /// What the value of an option that may hold spaces can be, longest first: it ends at the next word that starts with
    /// `-`, but a folder's name may hold such a word too, so each cut is a candidate.
    static func values(of option: String, in arguments: String) -> [String] {
        guard let found = arguments.range(of: " \(option) ") else {
            return []
        }
        let rest = arguments[found.upperBound...]
        var values = rest.isEmpty ? [] : [String(rest)]
        var start = rest.startIndex
        while let next = rest.range(of: " -", range: start ..< rest.endIndex) {
            values.insert(String(rest[..<next.lowerBound]), at: min(values.count, 1))
            start = next.upperBound
        }
        return values
    }

    /// Another app's container. Reading in one can raise a macOS privacy prompt.
    static func isInAppContainer(_ path: String) -> Bool {
        path.contains("/Library/Containers/") || path.contains("/Library/Group Containers/")
    }

    /// Whether reading a guest's settings at `path` can raise a macOS privacy prompt.
    static func mayPrompt(reading path: String, home: String) -> Bool {
        let folders = ["Desktop", "Documents", "Downloads", "Library/Mobile Documents", "Library/CloudStorage"]
        return isInAppContainer(path) || folders.contains { folder in
            path.hasPrefix((home as NSString).appendingPathComponent(folder) + "/")
        }
    }

    /// The `.vmx` file VMware Fusion is given last. Its path may hold spaces, so it starts at the last ` /`.
    static func virtualMachineConfigurationPath(inVMwareArguments arguments: String) -> String? {
        guard arguments.hasSuffix(".vmx"), let start = arguments.range(of: " /", options: .backwards) else {
            return nil
        }
        return "/" + arguments[start.upperBound...]
    }

    /// Parallels' `config.pvs`, for its own hypervisor's guests and its macOS guests alike. Memory is in MiB.
    static func parallelsGuest(config data: Data, isMacOSBundle: Bool = false) -> ToolGuest? {
        guard let document = xml(data),
              let cpus = number(document, "/ParallelsVirtualMachine/Hardware/Cpu/Number"),
              let memory = number(document, "/ParallelsVirtualMachine/Hardware/Memory/RAM") else {
            return nil
        }
        // Parallels' guest types: 7 is macOS, 8 Windows and 9 Linux.
        let systems: [String: GuestOS] = ["7": .macOS, "8": .other, "9": .linux]
        let type = text(document, "/ParallelsVirtualMachine/Settings/General/OsType").flatMap { systems[$0] }
        let os: GuestOS = isMacOSBundle ? .macOS : type ?? .other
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
        guard let document = xml(data),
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
        func single(_ long: String, _ short: String) -> UInt32? {
            let found = values(ofFlags: [long, short], in: arguments)
            guard found.count == 1 else {
                return nil
            }
            return found.first.flatMap { UInt32($0) }.flatMap { $0 > 0 ? $0 : nil }
        }
        guard let cpus = single("--cpus", "-c"), let memory = single("--memory", "-m") else {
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
        // A system UTM does not name here might be macOS, so it is left unread.
        let systems: [String: GuestOS] = ["macOS": .macOS, "Linux": .linux, "None": .other]
        guard let os = systems[value.system.boot.operatingSystem] else {
            return nil
        }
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
            guard let os = vfkitSystem(line) else {
                return nil
            }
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
    /// The values given to a flag in any spelling vfkit's parser takes: `--flag v`, `--flag=v`, `-f v`.
    static func values(ofFlags flags: [String], in arguments: String) -> [Substring] {
        let words = arguments.split(separator: " ")
        return words.indices.compactMap { index in
            let parts = words[index].split(separator: "=", maxSplits: 1)
            guard let flag = parts.first, flags.contains(String(flag)) else {
                return nil
            }
            if parts.count == 2 {
                return parts[1]
            }
            return words.indices.contains(index + 1) ? words[index + 1] : ""
        }
    }

    /// macOS needs its own boot loader, and EFI boots any other system without saying which. Nil when vfkit's arguments
    /// say neither, as the guest might then be macOS.
    static func vfkitSystem(_ arguments: String) -> GuestOS? {
        let loaders = values(ofFlags: ["--bootloader", "-b"], in: arguments).map { $0.prefix { $0 != "," } }
        if loaders.contains("macos") {
            return .macOS
        }
        if loaders.contains("linux") || !values(ofFlags: ["--kernel", "-k"], in: arguments).isEmpty {
            return .linux
        }
        return loaders.contains("efi") ? .other : nil
    }

    /// External entities are never loaded: a guest's settings file is not trusted to name other files.
    static func xml(_ data: Data) -> XMLDocument? {
        try? XMLDocument(data: data, options: .nodeLoadExternalEntitiesNever)
    }

    static func text(_ document: XMLDocument, _ path: String) -> String? {
        (try? document.nodes(forXPath: path))?.first?.stringValue
    }

    static func number(_ document: XMLDocument, _ path: String) -> Int? {
        text(document, path).flatMap { UInt32($0) }.flatMap { $0 > 0 ? Int($0) : nil }
    }

    static func system(named name: String?) -> GuestOS {
        let linux = ["linux", "ubuntu", "debian", "fedora", "redhat", "rhel", "centos", "suse", "arch", "oracle", "photon"]
        let lowercased = name?.lowercased() ?? ""
        if lowercased.contains("darwin") || lowercased.contains("macos") {
            return .macOS
        }
        return linux.contains { lowercased.contains($0) } && !lowercased.contains("windows") ? .linux : .other
    }
}
