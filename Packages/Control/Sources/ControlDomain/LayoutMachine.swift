import ControlProtocol
import Foundation
import VirtualMachineDomain

extension VMLayout.Machine {
    /// A machine `images list` reports, as the layout check reads it. A guest in a Tart library other than the selected one is
    /// not managed by Tartelet; a launcher VM has no library and is.
    init(
        _ image: LocalImage, selectedLibrary: String, isProtected: Bool, pool: VMLayout.Pool?, guestName: String?
    ) {
        let guest: VMLayout.Guest = switch image.spec?.os {
        case .macOS:
            .darwin
        case .linux:
            .linux
        case .other, nil:
            .other
        }
        let isLauncher = image.library == nil
        var isRunning = false
        if case .running = image.state {
            isRunning = true
        }
        self.init(
            name: image.name, guest: guest, use: VMLayout.Use(rawValue: image.use.rawValue) ?? .unused,
            isProtected: isProtected, isRunning: isRunning,
            isManaged: isLauncher || image.library.map { ManualMachineID(library: $0, name: "").library } == selectedLibrary,
            isLauncher: isLauncher, pool: pool, guestName: guestName
        )
    }
}

extension VMLayout.Machine {
    /// The running guests no listed machine stands for, each as a machine Tartelet does not manage, so it is shown and a
    /// macOS one holds its seat once. A Tart machine's row stands for the guest in its folder. A running launcher VM's row
    /// stands for one guest: the one carrying a name it claims, or else, on macOS, one of its own size, since a guest on
    /// Apple Virtualization names no process that started it. A macOS guest is left to the launcher VM's row only when
    /// that row holds a seat for it.
    static func unlisted(
        _ guests: [RunningGuest], images: [LocalImage], machines: [VMLayout.Machine], claimedNames: (String) -> [String]
    ) -> [VMLayout.Machine] {
        let listed = Set(images.compactMap { image in
            image.library.map { ManualMachineID(library: $0, name: "").library + "/vms/" + image.name }
        })
        var rest = guests.filter { !listed.contains(folder(of: $0)) }
        for image in images where image.library == nil {
            guard case .running = image.state else {
                continue
            }
            let names = Set([image.name] + claimedNames(image.name))
            let holdsSeat = machines.contains { $0.isLauncher && $0.name == image.name && VMLayout.holdsSeat($0) }
            let named = rest.firstIndex { names.contains(name(of: $0)) && (holdsSeat || $0.spec.os != .macOS) }
            let sameSize = rest.firstIndex { holdsSeat && $0.spec.os == .macOS && $0.spec == image.spec }
            if let index = named ?? sameSize {
                rest.remove(at: index)
            }
        }
        var taken = Set(images.map(\.name))
        return rest.map { guest in
            var name = name(of: guest)
            var number = 1
            while !taken.insert(name).inserted {
                number += 1
                name = "\(Self.name(of: guest)) (\(number))"
            }
            let system: VMLayout.Guest = switch guest.spec.os {
            case .macOS:
                .darwin
            case .linux:
                .linux
            case .other:
                .other
            }
            return VMLayout.Machine(name: name, guest: system, use: .unused, isRunning: true, isManaged: false)
        }
    }

    private static func name(of guest: RunningGuest) -> String {
        guest.displayName ?? (guest.vmDirectory as NSString).lastPathComponent
    }

    /// A Tart guest's folder with its library written as the manual VM list writes it.
    private static func folder(of guest: RunningGuest) -> String {
        let directory = guest.vmDirectory as NSString
        let parent = directory.deletingLastPathComponent as NSString
        guard parent.lastPathComponent == "vms" else {
            return guest.vmDirectory
        }
        return ManualMachineID(library: parent.deletingLastPathComponent, name: "").library + "/vms/" + directory.lastPathComponent
    }
}
