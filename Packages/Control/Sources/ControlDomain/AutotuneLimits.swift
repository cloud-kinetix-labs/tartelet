import ControlProtocol
import Foundation
import HistoryDomain
import SettingsDomain
import VirtualMachineDomain

/// Whether a value sits inside the `autotune.*` limits, and how advice is clamped to them.
extension AutotuneCommands {
    /// Nil when unset, or when the pool's maximum on this Mac is below the stored lower bound.
    func countLimits(_ pool: RunnerPool, _ guardrails: AutotuneSettings) -> ClosedRange<Int>? {
        guard let limits = pool == .macOS ? guardrails.macOSCount : guardrails.linuxCount else {
            return nil
        }
        let upper = min(limits.upperBound, maximumCounts[pool] ?? limits.upperBound)
        return limits.lowerBound <= upper ? limits.lowerBound ... upper : nil
    }

    /// Why one of these values is outside `guardrails`, or nil. `listed` also requires a template to be in `autotune.templates`.
    func outsideLimits(_ values: [(key: String, value: String)], _ guardrails: AutotuneSettings, listed: Bool) async -> String? {
        for (key, value) in values {
            for pool in RunnerPool.allCases {
                if key == "\(pool.rawValue).count" {
                    guard let limits = countLimits(pool, guardrails), let count = Int(value), limits.contains(count) else {
                        return "\(key) \(value) is outside autotune.\(key) \(countLimits(pool, guardrails).map(Self.text) ?? "(unset)")"
                    }
                }
                if key == "\(pool.rawValue).template" {
                    guard guardrails.vcpus != nil || guardrails.memoryGiB != nil else {
                        return "autotune.vcpus and autotune.memoryGiB are no longer set"
                    }
                    if listed, !guardrails.templates.contains(value) {
                        return "\(value) is not in autotune.templates"
                    }
                    guard let spec = await templateSpec(of: value, for: pool) else {
                        return "the size of \(value) cannot be read"
                    }
                    if let outside = Self.sizeOutside(spec, guardrails) {
                        return "\(value) is outside the limits: \(outside)"
                    }
                }
            }
        }
        return nil
    }

    static func sizeOutside(_ spec: GuestSpec, _ guardrails: AutotuneSettings) -> String? {
        if let limits = guardrails.vcpus, !limits.contains(spec.cpuCount) {
            return "\(spec.cpuCount) vCPUs, autotune.vcpus \(text(limits))"
        }
        let gib = Double(spec.memoryBytes) / Double(1 << 30)
        if let limits = guardrails.memoryGiB, gib < Double(limits.lowerBound) || gib > Double(limits.upperBound) {
            return "\(RunnerSize.gib(spec.memoryBytes)), autotune.memoryGiB \(text(limits))"
        }
        return nil
    }

    /// The advised value clamped to `limits`, or `current` when there is no advice or the clamp would not move towards it.
    static func step(_ advised: Int?, from current: Int, within limits: ClosedRange<Int>?) -> Int {
        guard let advised, let limits else {
            return current
        }
        let next = min(max(advised, limits.lowerBound), limits.upperBound)
        return towards(advised, from: current, next) ? next : current
    }

    /// True when `next` differs from `current` and moves the same way as the advice.
    static func towards(_ advised: Int, from current: Int, _ next: Int) -> Bool {
        next != current && (next - current).signum() == (advised - current).signum()
    }

    static func number(_ value: DiagnosisValue?) -> Double? {
        if case let .number(number)? = value {
            return number
        }
        return nil
    }

    static func text(_ range: ClosedRange<Int>) -> String {
        "\(range.lowerBound)-\(range.upperBound)"
    }
}
