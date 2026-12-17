import Foundation
import VirtualMachineDomain

/// Reads a capacity estimate back to the operator using the policy's own numbers.
enum CapacityText {
    static func gib(_ bytes: UInt64) -> String {
        gib(signed: Int64(bytes))
    }

    static func gib(signed bytes: Int64) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.maximumFractionDigits = 1
        let value = Double(bytes) / Double(1 << 30)
        return L10n.Settings.Capacity.gib(formatter.string(from: NSNumber(value: value)) ?? "\(value)")
    }

    static func counts(macOS: Int, linux: Int) -> String {
        L10n.Settings.Capacity.counts(macOS, linux)
    }

    /// A drive is named by what it holds, not by its device identifier.
    static func driveName(_ roles: [StorageRole]) -> String {
        if roles.contains(.virtualMachines) {
            return roles.contains(.startup) ? L10n.Settings.Capacity.Drive.shared : L10n.Settings.Capacity.Drive.virtualMachines
        }
        return roles.contains(.startup) ? L10n.Settings.Capacity.Drive.startup : L10n.Settings.Capacity.Drive.cache
    }

    static func resourceName(_ resource: CapacityResource) -> String {
        switch resource {
        case .cpu:
            L10n.Settings.Capacity.Resource.cpu
        case .memory:
            L10n.Settings.Capacity.Resource.memory
        case .macOSGuests:
            L10n.Settings.Capacity.Resource.macos
        case let .storage(_, roles):
            sentenceCase(driveName(roles))
        }
    }

    static func sentenceCase(_ text: String) -> String {
        text.prefix(1).uppercased() + text.dropFirst()
    }

    static func amount(_ value: UInt64, of resource: CapacityResource) -> String {
        switch resource {
        case .cpu, .macOSGuests:
            "\(value)"
        case .memory, .storage:
            gib(value)
        }
    }

    static func signedAmount(_ value: Int64, of resource: CapacityResource) -> String {
        switch resource {
        case .cpu, .macOSGuests:
            "\(value)"
        case .memory, .storage:
            gib(signed: value)
        }
    }

    /// Only the parts that are not zero, e.g. "Host reserve 4 · new 14".
    static func breakdown(_ usage: ResourceUsage) -> String {
        let parts: [(UInt64, (Any) -> String)] = [
            (usage.reserved, L10n.Settings.Capacity.Part.reserve),
            (usage.external, L10n.Settings.Capacity.Part.external),
            (usage.committed, L10n.Settings.Capacity.Part.running),
            (usage.proposed, L10n.Settings.Capacity.Part.new)
        ]
        return sentenceCase(parts.filter { $0.0 > 0 }.map { $0.1(amount($0.0, of: usage.resource)) }.joined(separator: " · "))
    }

    static func roleName(_ role: StorageRole) -> String {
        switch role {
        case .virtualMachines:
            L10n.Settings.Capacity.Role.virtualMachines
        case .cache:
            L10n.Settings.Capacity.Role.cache
        case .startup:
            L10n.Settings.Capacity.Role.startup
        }
    }

    static func pressure(_ pressure: MemoryPressure) -> String {
        switch pressure {
        case .normal:
            L10n.Settings.Capacity.Pressure.normal
        case .warning:
            L10n.Settings.Capacity.Pressure.warning
        case .critical:
            L10n.Settings.Capacity.Pressure.critical
        }
    }

    static func shortfall(_ shortfall: CapacityShortfall) -> String {
        switch shortfall.resource {
        case .cpu:
            L10n.Settings.Capacity.Shortfall.cpu(Int(shortfall.required), Int(shortfall.available))
        case .memory:
            L10n.Settings.Capacity.Shortfall.memory(gib(shortfall.required), gib(shortfall.available))
        case .macOSGuests:
            L10n.Settings.Capacity.Shortfall.macos(Int(shortfall.available), Int(shortfall.required))
        case let .storage(_, roles):
            L10n.Settings.Capacity.Shortfall.storage(
                driveName(roles),
                gib(shortfall.required),
                gib(shortfall.available),
                gib(shortfall.deficit)
            )
        }
    }

    static func hold(_ reason: CapacityHoldReason) -> String {
        switch reason {
        case let .memoryPressure(level):
            L10n.Settings.Capacity.Hold.pressure(pressure(level))
        case let .missingVolume(role):
            L10n.Settings.Capacity.Hold.missingVolume(roleName(role))
        case let .inventoryUnknown(detail):
            L10n.Settings.Capacity.Hold.inventory(detail)
        case let .snapshotUnavailable(detail):
            L10n.Settings.Capacity.Hold.snapshot(detail)
        case let .shortfall(value):
            shortfall(value)
        }
    }

    /// "Best fit: 2 macOS and 1 Linux. Another Linux guest would need 136 GiB on the shared drive, which has 130 GiB free."
    static func linuxFit(_ fit: CapacityEstimate.LinuxFit, in estimate: CapacityEstimate, macOSCount: Int) -> String {
        switch fit {
        case let .fits(linux, limit):
            let best = L10n.Settings.Capacity.bestFit(counts(macOS: macOSCount, linux: linux))
            let needed = estimate.usage(macOSCount: macOSCount, linuxCount: linux)
            return best + " " + next(limit, neededAtFit: { resource in needed.first { $0.resource == resource }?.needed ?? 0 })
        case let .macOSDoesNotFit(shortfalls):
            return L10n.Settings.Capacity.macosDoesNotFit(shortfalls.map(shortfall).joined(separator: " "))
        case let .templateMissing(pool):
            return L10n.Settings.Capacity.templateMissing(pool.title)
        case let .unknown(reason):
            return L10n.Settings.Capacity.cannotSuggest(hold(reason))
        }
    }

    private static func next(_ limit: CapacityEstimate.FitLimit, neededAtFit: (CapacityResource) -> UInt64) -> String {
        switch limit {
        case .poolMaximum:
            return L10n.Settings.Capacity.Next.poolMaximum
        case let .shortfall(next):
            switch next.resource {
            case .cpu:
                return L10n.Settings.Capacity.Next.cpu(Int(next.required), Int(next.available))
            case .memory:
                return L10n.Settings.Capacity.Next.memory(gib(next.required), gib(next.available))
            case let .storage(_, roles):
                return L10n.Settings.Capacity.Next.storage(
                    gib(neededAtFit(next.resource)),
                    gib(next.available),
                    driveName(roles),
                    gib(next.required)
                )
            case .macOSGuests:
                return shortfall(next)
            }
        }
    }
}
