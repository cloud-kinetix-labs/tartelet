import ControlProtocol
import Foundation

/// The Mac itself, as every listing shows it: its own row beside the VMs, saying `where: host`.
enum HostIdentity {
    static func current() -> VMLayout.HostPlace {
        VMLayout.HostPlace(
            name: Host.current().localizedName ?? ProcessInfo.processInfo.hostName,
            cpus: ProcessInfo.processInfo.processorCount,
            memoryBytes: ProcessInfo.processInfo.physicalMemory
        )
    }
}
