import Foundation
import VirtualMachineDomain

/// Apple Virtualization guests outside Tart, such as Lume's, sized from the folder their process holds open.
extension HostProbeParsing {
    struct UnreadableProcess: Equatable {
        var pid: Int32
        var tool: String
    }

    /// One Apple Virtualization process, tied to the folder of the disk it holds and the size read from that folder.
    struct VirtualizationProcess: Equatable {
        var pid: Int32
        var directory: String?
        var spec: GuestSpec?
        /// The name its tool's description gives; the folder's name stands in without one.
        var name: String?
    }

    /// Reads a guest's size from its `config.json`. Tart and Lume both write `cpuCount`, `memorySize` in bytes and `os`.
    static func guestSpec(fromVirtualMachineConfig data: Data) -> GuestSpec? {
        struct Config: Decodable {
            let os: String
            let cpuCount: Int
            let memorySize: UInt64
        }
        guard let config = try? JSONDecoder().decode(Config.self, from: data), config.cpuCount > 0, config.memorySize > 0 else {
            return nil
        }
        let systems: [String: GuestOS] = ["darwin": .macOS, "macOS": .macOS, "linux": .linux]
        return systems[config.os].map { GuestSpec(os: $0, cpuCount: config.cpuCount, memoryBytes: config.memorySize) }
    }

    /// The folder holding the disk a Virtualization process has open: Tart and Lume keep `disk.img` and `nvram.bin` there.
    static func virtualizationDirectory(fromLsof output: String) -> String? {
        output.split(separator: "\n")
            .first { $0.hasPrefix("n/") && ($0.hasSuffix("/disk.img") || $0.hasSuffix("/nvram.bin")) }
            .map { (String($0.dropFirst()) as NSString).deletingLastPathComponent }
    }

    /// Where a Virtualization process may keep the description of its guest, best candidate first: the folders of
    /// `disk.img` and `nvram.bin`, then the folders of any other disk image the process holds open on a numbered
    /// descriptor and that is at least `minimumDiskBytes` large (a `data.img`, a Lima `disk`). Needs `lsof -Ffns`.
    /// Libraries and mapped files have no number, so they never count; a shared folder's large files can, which is why
    /// the caller reads each candidate in turn and takes the first that describes a guest.
    static func virtualizationDirectories(fromLsof output: String, minimumDiskBytes: UInt64 = 1 << 30) -> [String] {
        var known: [String] = []
        var large: [String] = []
        var descriptorIsNumber = false
        var size: UInt64?
        for line in output.split(separator: "\n") {
            switch line.first {
            case "f":
                descriptorIsNumber = line.dropFirst().allSatisfy(\.isNumber)
                size = nil
            case "s":
                size = UInt64(line.dropFirst())
            case "n" where line.hasPrefix("n/"):
                let path = String(line.dropFirst())
                let directory = (path as NSString).deletingLastPathComponent
                if path.hasSuffix("/disk.img") || path.hasSuffix("/nvram.bin") {
                    known.append(directory)
                } else if descriptorIsNumber, let size, size >= minimumDiskBytes {
                    large.append(directory)
                }
            default:
                break
            }
        }
        var seen = Set<String>()
        return (known + large).filter { seen.insert($0).inserted }
    }

    /// Reads a Lima instance's size from its `lima.yaml`: `cpus: 4` and `memory: 6144MiB` at the top level.
    static func guestSpec(fromLimaConfig text: String) -> GuestSpec? {
        // Lima's guest is Linux unless `os` says otherwise.
        var os = GuestOS.linux
        var cpus: Int?
        var memory: UInt64?
        for line in text.split(separator: "\n") where !line.hasPrefix(" ") && !line.hasPrefix("#") {
            let unwanted = CharacterSet.whitespaces.union(CharacterSet(charactersIn: "\"'"))
            let pair = line.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: unwanted) }
            guard pair.count == 2 else {
                continue
            }
            switch pair[0] {
            case "cpus":
                cpus = Int(pair[1])
            case "memory":
                memory = limaBytes(pair[1])
            case "os":
                os = limaSystem(pair[1])
            default:
                break
            }
        }
        guard let cpus, cpus > 0, let memory, memory > 0 else {
            return nil
        }
        return GuestSpec(os: os, cpuCount: cpus, memoryBytes: memory)
    }

    /// The system an `os:` value names. Any value it does not know reads as Linux, so that this line never leaves a
    /// guest unsized: Lima does not start a guest whose `os` it refuses.
    private static func limaSystem(_ value: String) -> GuestOS {
        // The value arrives without its outer quotes and spaces; a comment starts at a `#` that begins it or follows a space
        // or a closing quote. YAML tags and anchors may stand before the name.
        let name = value.replacingOccurrences(of: #"(^|[\s"'])#.*"#, with: "", options: .regularExpression)
            .split(whereSeparator: \.isWhitespace)
            .drop { $0.hasPrefix("!") || $0.hasPrefix("&") }
            .joined(separator: " ")
            .trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
        let systems: [String: GuestOS] = ["darwin": .macOS, "freebsd": .other, "windows": .other]
        return systems[name.lowercased()] ?? .linux
    }

    /// Reads the size from a launch description with `cpus` and `memory_mib`, kept beside the disk by some launchers.
    static func guestSpec(fromLaunchDescription data: Data) -> GuestSpec? {
        struct Description: Decodable {
            let cpus: Int
            let memory_mib: UInt64
        }
        guard let description = try? JSONDecoder().decode(Description.self, from: data),
              description.cpus > 0, description.memory_mib > 0 else {
            return nil
        }
        return GuestSpec(os: .other, cpuCount: description.cpus, memoryBytes: description.memory_mib << 20)
    }

    /// UTM keeps an Apple guest's disks in `Name.utm/Data` and describes it one folder up.
    static func isUTMDiskFolder(_ directory: String) -> Bool {
        let path = directory as NSString
        return path.lastPathComponent == "Data" && (path.deletingLastPathComponent as NSString).pathExtension == "utm"
    }

    /// The files that describe the guest whose disk is in `directory`, in the order they are tried.
    static func guestDescriptions(
        inDirectory directory: String, automaticCPUCount: Int
    ) -> [(file: String, read: (Data) -> ToolGuest?)] {
        func unnamed(_ spec: GuestSpec?) -> ToolGuest? {
            spec.map { ToolGuest(spec: $0) }
        }
        let isMacOSBundle = (directory as NSString).pathExtension == "macvm"
        var files: [(file: String, read: (Data) -> ToolGuest?)] = [
            ("config.json", { unnamed(guestSpec(fromVirtualMachineConfig: $0)) }),
            ("lima.yaml", { unnamed(String(data: $0, encoding: .utf8).flatMap { guestSpec(fromLimaConfig: $0) }) }),
            ("vm.json", { unnamed(guestSpec(fromLaunchDescription: $0)) }),
            // Parallels runs only macOS guests on Apple Virtualization, so one whose type says nothing is left unread.
            ("config.pvs", { data in
                parallelsGuest(config: data, isMacOSBundle: isMacOSBundle).flatMap { $0.spec.os == .macOS ? $0 : nil }
            })
        ]
        if isUTMDiskFolder(directory) {
            files.append(("../config.plist", { utmGuest(configuration: $0, automaticCPUCount: automaticCPUCount) }))
        }
        return files
    }

    private static func limaBytes(_ text: String) -> UInt64? {
        let units: [(suffix: String, bytes: UInt64)] = [
            ("TiB", 1 << 40), ("GiB", 1 << 30), ("MiB", 1 << 20), ("KiB", 1 << 10),
            ("TB", 1_000_000_000_000), ("GB", 1_000_000_000), ("MB", 1_000_000), ("KB", 1_000)
        ]
        guard let unit = units.first(where: { text.hasSuffix($0.suffix) }),
              let amount = Double(text.dropLast(unit.suffix.count)), amount > 0, amount.isFinite else {
            return nil
        }
        return UInt64(amount * Double(unit.bytes))
    }

    static func inventory(
        tartGuests: [RunningGuest],
        virtualizationProcesses: [VirtualizationProcess],
        otherGuests: [RunningGuest],
        unreadable: [UnreadableProcess]
    ) -> GuestInventory {
        // Other hypervisors do not use Virtualization.framework, so only Tart and other Apple Virtualization guests account
        // for its processes.
        let tartDirectories = Set(tartGuests.map(\.vmDirectory))
        var unmatchedTartGuests = tartGuests.count
        var unidentified: [Int32] = []
        var appleGuests: [RunningGuest] = []
        for process in virtualizationProcesses {
            guard let directory = process.directory else {
                unidentified.append(process.pid)
                continue
            }
            if tartDirectories.contains(directory) {
                unmatchedTartGuests -= 1
                continue
            }
            let name = process.name ?? (directory as NSString).lastPathComponent
            guard let spec = process.spec else {
                return .unknown("the CPU and memory of \(name) (\(directory), Virtualization process \(process.pid)) could not be read")
            }
            appleGuests.append(RunningGuest(vmDirectory: directory, spec: spec, displayName: name))
        }
        // A process not tied to a folder is taken to be a Tart guest's while Tart guests remain unmatched.
        if unidentified.count > max(unmatchedTartGuests, 0) {
            return .unknown("the virtual machine in Virtualization process \(unidentified[max(unmatchedTartGuests, 0)]) could not be identified")
        }
        if let process = unreadable.first {
            var reason = "the CPU and memory of the \(process.tool) virtual machine in process \(process.pid) could not be read"
            if process.tool == Tool.orbStack.rawValue {
                reason += "; set both limits in OrbStack's settings"
            }
            return .unknown(reason)
        }
        return .known(tartGuests + appleGuests + otherGuests)
    }
}
