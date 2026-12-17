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

    static func shortName(_ resource: CapacityResource) -> String {
        if case let .storage(device, _) = resource {
            return device
        }
        return resourceName(resource)
    }

    static func resourceName(_ resource: CapacityResource) -> String {
        switch resource {
        case .cpu:
            L10n.Settings.Capacity.Resource.cpu
        case .memory:
            L10n.Settings.Capacity.Resource.memory
        case .macOSGuests:
            L10n.Settings.Capacity.Resource.macos
        case let .storage(device, roles):
            L10n.Settings.Capacity.device(device, roles.map(roleName).joined(separator: ", "))
        }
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
            L10n.Settings.Capacity.Shortfall.macos(Int(shortfall.required), Int(shortfall.available))
        case .storage:
            L10n.Settings.Capacity.Shortfall.storage(
                resourceName(shortfall.resource),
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

    static func linuxFit(_ fit: CapacityEstimate.LinuxFit, in estimate: CapacityEstimate, macOSCount: Int) -> String {
        switch fit {
        case let .fits(linux, .shortfall(next)):
            let atFit = estimate.usage(macOSCount: macOSCount, linuxCount: linux).first { $0.resource == next.resource }
            return L10n.Settings.Capacity.linuxLimit(
                linux,
                shortName(next.resource),
                amount(atFit?.needed ?? 0, of: next.resource),
                amount(next.available, of: next.resource),
                amount(next.required, of: next.resource)
            )
        case let .fits(linux, .poolMaximum(maximum)):
            return L10n.Settings.Capacity.linuxFits(linux) + " " + L10n.Settings.Capacity.linuxPoolMaximum(maximum)
        case let .macOSDoesNotFit(shortfalls):
            return L10n.Settings.Capacity.macosDoesNotFit(macOSCount, shortfalls.map(shortfall).joined(separator: " "))
        case let .templateMissing(pool):
            return L10n.Settings.Capacity.templateMissing(pool.title)
        case let .unknown(reason):
            return L10n.Settings.Capacity.cannotSuggest(hold(reason))
        }
    }
}
