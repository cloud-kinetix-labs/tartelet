import Foundation
import VirtualMachineDomain

// QEMU guests are recognized by QEMU's own options rather than by executable or app names, since
// apps bundle QEMU under their own names. Anything that cannot be read with confidence is reported
// as unreadable, which holds new starts, instead of being guessed.
extension HostProbeParsing {
    static func isQEMU(_ arguments: [Substring]) -> Bool {
        if let executable = arguments.first?.split(separator: "/").last, executable.hasPrefix("qemu-system-") {
            return true
        }
        return zip(arguments, arguments.dropFirst()).contains { option, value in
            switch normalizedOption(option) {
            case "-accel":
                true
            case "-machine", "-M":
                value.split(separator: ",").contains { $0.hasPrefix("accel=") }
            default:
                false
            }
        }
    }

    /// QEMU's defaults apply when an option is absent: one CPU, and no reliable memory size, so `-m` is required.
    static func qemuGuestSpec(_ arguments: [Substring]) -> GuestSpec? {
        let options = arguments.map(normalizedOption)
        guard !options.contains("-readconfig") else {
            return nil
        }
        // A repeated option or one without a value is dubious, so it reads as unknown.
        func values(of option: String) -> [Substring]? {
            let indices = options.indices.filter { options[$0] == option }
            guard indices.count <= 1, indices.allSatisfy({ arguments.indices.contains($0 + 1) }) else {
                return nil
            }
            return indices.map { arguments[$0 + 1] }
        }
        guard let smp = values(of: "-smp"), let memory = values(of: "-m")?.first,
              let memoryBytes = qemuMemoryBytes(memory),
              let cpuCount = smp.isEmpty ? 1 : qemuCPUCount(smp[0]) else {
            return nil
        }
        return GuestSpec(os: .other, cpuCount: cpuCount, memoryBytes: memoryBytes)
    }

    /// The guest's `-name` (or its `guest=` part), only when it is a short plain name; nothing else is ever shown.
    /// `ps` prints the arguments joined by single spaces, so a name that contains spaces runs up to the next option, or
    /// up to a disk image given without an option.
    static func qemuDisplayName(_ arguments: [Substring]) -> String? {
        let options = arguments.map(normalizedOption)
        guard let index = options.firstIndex(of: "-name") else {
            return nil
        }
        let imageSuffixes = [".img", ".qcow", ".qcow2", ".raw", ".iso", ".vmdk", ".vdi", ".vhd", ".vhdx", ".vpc", ".qed", ".dmg"]
        let parts = arguments[(index + 1)...].prefix { word in
            !word.hasPrefix("-") && !word.contains("/") && !imageSuffixes.contains { word.lowercased().hasSuffix($0) }
        }
            .joined(separator: " ").split(separator: ",", omittingEmptySubsequences: false)
        let value = parts.first { $0.hasPrefix("guest=") }.map { $0.dropFirst("guest=".count) }
            ?? parts.first.flatMap { $0.contains("=") ? nil : $0 }
        return value.flatMap { plainName(String($0)) }
    }

    /// A short plain name, the only kind read from a guest's arguments or settings that is ever shown.
    static func plainName(_ name: String) -> String? {
        guard (1 ... 40).contains(name.count),
              name.allSatisfy({ ($0.isLetter || $0.isNumber || " ._-".contains($0)) && $0.isASCII }) else {
            return nil
        }
        return name
    }

    /// The most CPUs the guest can use: `maxcpus` or the topology when they exceed the CPUs online at boot.
    static func qemuCPUCount(_ value: Substring) -> Int? {
        var counts: [Int] = []
        var topology: Int?
        for (index, part) in value.split(separator: ",", omittingEmptySubsequences: false).enumerated() {
            if index == 0, let count = Int(part) {
                counts.append(count)
                continue
            }
            let pair = part.split(separator: "=", maxSplits: 1)
            guard pair.count == 2, let count = Int(pair[1]) else {
                return nil
            }
            switch pair[0] {
            case "cpus", "maxcpus":
                counts.append(count)
            case "sockets", "dies", "clusters", "modules", "books", "drawers", "cores", "threads":
                topology = (topology ?? 1).multipliedReportingOverflow(by: count).partialValue
            default:
                return nil
            }
        }
        guard let count = (counts + [topology ?? 0]).max(), count > 0, counts.allSatisfy({ $0 > 0 }), (topology ?? 1) > 0 else {
            return nil
        }
        return count
    }

    /// The most memory the guest can use, `maxmem` included. A size without a unit is in MiB, as in QEMU.
    static func qemuMemoryBytes(_ value: Substring) -> UInt64? {
        var sizes: [UInt64] = []
        for (index, part) in value.split(separator: ",", omittingEmptySubsequences: false).enumerated() {
            let pair = part.split(separator: "=", maxSplits: 1)
            if index == 0, pair.count == 1 {
                guard let size = qemuSize(part) else {
                    return nil
                }
                sizes.append(size)
                continue
            }
            guard pair.count == 2 else {
                return nil
            }
            switch pair[0] {
            case "size", "maxmem":
                guard let size = qemuSize(pair[1]) else {
                    return nil
                }
                sizes.append(size)
            case "slots":
                guard Int(pair[1]) != nil else {
                    return nil
                }
            default:
                return nil
            }
        }
        return sizes.max()
    }
}

private extension HostProbeParsing {
    static func normalizedOption(_ argument: Substring) -> String {
        argument.hasPrefix("--") ? String(argument.dropFirst()) : String(argument)
    }

    static func qemuSize(_ text: Substring) -> UInt64? {
        let units: [Character: Double] = ["B": 1, "K": 0x400, "M": 0x10_0000, "G": 0x4000_0000, "T": 0x100_0000_0000]
        var number = text
        var unit = units["M"]!
        if let last = text.last?.uppercased().first, last.isLetter {
            guard let multiplier = units[last] else {
                return nil
            }
            unit = multiplier
            number = text.dropLast()
        }
        // Anything at or above 1 PiB is not a real guest on one Mac.
        guard let amount = Double(number), amount.isFinite, amount > 0, amount * unit < 0x4_0000_0000_0000 else {
            return nil
        }
        return UInt64((amount * unit).rounded(.up))
    }
}
