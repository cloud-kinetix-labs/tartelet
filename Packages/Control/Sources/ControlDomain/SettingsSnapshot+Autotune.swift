import ControlProtocol
import Foundation
import HistoryDomain
import SettingsDomain
import VirtualMachineDomain

/// The `autotune.*` keys of `settings get|set`: the controller's switch and guardrails.
extension SettingsSnapshot {
    static let autotunePrefix = "autotune."

    var autotuneValues: [String: SettingsJSON] {
        [
            "autotune.enabled": .bool(autotune.enabled),
            "autotune.macOS.count": Self.rangeValue(autotune.macOSCount),
            "autotune.linux.count": Self.rangeValue(autotune.linuxCount),
            "autotune.vcpus": Self.rangeValue(autotune.vcpus),
            "autotune.memoryGiB": Self.rangeValue(autotune.memoryGiB),
            "autotune.templates": .string(autotune.templates.joined(separator: ",")),
            "autotune.cooldown": .string(autotune.cooldown),
            "autotune.holdout": .string(autotune.holdout),
            "autotune.regressionPercent": .integer(autotune.regressionPercent),
            "autotune.minimumConfidence": .integer(autotune.minimumConfidence)
        ]
    }

    mutating func applyAutotune(_ key: String, _ raw: String, maxima: [RunnerPool: Int]) throws -> Bool {
        switch key {
        case "autotune.enabled":
            autotune.enabled = try Self.bool(raw, key: key)
        case "autotune.macOS.count":
            autotune.macOSCount = try Self.range(raw, key: key, within: 0 ... (maxima[.macOS] ?? 2))
        case "autotune.linux.count":
            autotune.linuxCount = try Self.range(raw, key: key, within: 0 ... (maxima[.linux] ?? 0))
        case "autotune.vcpus":
            autotune.vcpus = try Self.range(raw, key: key, within: 1 ... ControlCommands.autotuneMaximumVCPUs)
        case "autotune.memoryGiB":
            autotune.memoryGiB = try Self.range(raw, key: key, within: 1 ... ControlCommands.autotuneMaximumMemoryGiB)
        case "autotune.templates":
            autotune.templates = HookOptIn.tokens(in: raw)
        case "autotune.cooldown":
            autotune.cooldown = try Self.duration(raw, key: key)
        case "autotune.holdout":
            autotune.holdout = try Self.duration(raw, key: key)
        case "autotune.regressionPercent":
            autotune.regressionPercent = try Self.bounded(raw, key: key, range: 1 ... 1_000)
        case "autotune.minimumConfidence":
            autotune.minimumConfidence = try Self.bounded(raw, key: key, range: 0 ... 100)
        default:
            return false
        }
        return true
    }

    private static func rangeValue(_ range: ClosedRange<Int>?) -> SettingsJSON {
        range.map { .string("\($0.lowerBound)-\($0.upperBound)") } ?? .null
    }

    /// `MIN-MAX`, or an empty value for no limits, which leaves that value unchanged.
    private static func range(_ raw: String, key: String, within bounds: ClosedRange<Int>) throws -> ClosedRange<Int>? {
        if raw.isEmpty {
            return nil
        }
        let parts = raw.split(separator: "-", omittingEmptySubsequences: false).map { Int($0) }
        guard parts.count == 2, let low = parts[0], let high = parts[1], low <= high, bounds.contains(low), bounds.contains(high) else {
            throw SettingsCommandError.invalidValue(
                key, "\(key) needs MIN-MAX with whole numbers from \(bounds.lowerBound) to \(bounds.upperBound), or an empty value"
            )
        }
        return low ... high
    }

    private static func duration(_ raw: String, key: String) throws -> String {
        let bounds = ControlCommands.autotuneDurationBounds
        guard let seconds = TelemetryDuration.parse(raw), seconds >= Double(bounds.lowerBound), seconds <= Double(bounds.upperBound) else {
            throw SettingsCommandError.invalidValue(key, "\(key) needs a duration from 1m to 90d, such as 30m, 6h or 2d")
        }
        return raw.trimmingCharacters(in: .whitespaces)
    }
}
