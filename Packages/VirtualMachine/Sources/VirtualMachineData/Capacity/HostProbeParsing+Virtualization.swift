import Foundation
import VirtualMachineDomain

/// Apple Virtualization guests outside Tart, such as Lume's, sized from the folder their process holds open.
extension HostProbeParsing {
    /// One Apple Virtualization process, tied to the folder of the disk it holds and the size read from that folder.
    struct VirtualizationProcess: Equatable {
        var pid: Int32
        var directory: String?
        var spec: GuestSpec?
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

    static func inventory(
        tartGuests: [RunningGuest],
        virtualizationProcesses: [VirtualizationProcess],
        otherGuests: [RunningGuest],
        unreadableProcessIDs: [Int32]
    ) -> GuestInventory {
        // QEMU does not use Virtualization.framework, so only Tart and other Apple Virtualization guests account for its processes.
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
            let name = (directory as NSString).lastPathComponent
            guard let spec = process.spec else {
                return .unknown("the CPU and memory of \(name) (\(directory), Virtualization process \(process.pid)) could not be read")
            }
            appleGuests.append(RunningGuest(vmDirectory: directory, spec: spec, displayName: name))
        }
        // A process not tied to a folder is taken to be a Tart guest's while Tart guests remain unmatched.
        if unidentified.count > max(unmatchedTartGuests, 0) {
            return .unknown("the virtual machine in Virtualization process \(unidentified[max(unmatchedTartGuests, 0)]) could not be identified")
        }
        if let pid = unreadableProcessIDs.first {
            return .unknown("the CPU and memory of the QEMU virtual machine in process \(pid) could not be read")
        }
        return .known(tartGuests + appleGuests + otherGuests)
    }
}
