import Foundation

/// Guardrails for the auto-tuning controller. Off by default, and a pool count or VM size it has no limits for is never changed.
public struct AutotuneSettings: Codable, Equatable, Sendable {
    public static let defaultCooldown = "24h"
    public static let defaultHoldout = "24h"
    public static let defaultRegressionPercent = 50
    public static let defaultMinimumConfidence = 50

    public var enabled = false
    public var macOSCount: ClosedRange<Int>?
    public var linuxCount: ClosedRange<Int>?
    public var vcpus: ClosedRange<Int>?
    public var memoryGiB: ClosedRange<Int>?
    /// Templates a VM size change may switch a pool to. Empty switches none.
    public var templates: [String] = []
    /// Durations as `settings set` takes them, such as 30m, 6h or 2d.
    public var cooldown = Self.defaultCooldown
    public var holdout = Self.defaultHoldout
    public var regressionPercent = Self.defaultRegressionPercent
    /// Recommendations below this confidence, in percent, are skipped.
    public var minimumConfidence = Self.defaultMinimumConfidence

    public init() {}

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try container.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        macOSCount = try container.decodeIfPresent(ClosedRange<Int>.self, forKey: .macOSCount)
        linuxCount = try container.decodeIfPresent(ClosedRange<Int>.self, forKey: .linuxCount)
        vcpus = try container.decodeIfPresent(ClosedRange<Int>.self, forKey: .vcpus)
        memoryGiB = try container.decodeIfPresent(ClosedRange<Int>.self, forKey: .memoryGiB)
        templates = try container.decodeIfPresent([String].self, forKey: .templates) ?? []
        cooldown = try container.decodeIfPresent(String.self, forKey: .cooldown) ?? Self.defaultCooldown
        holdout = try container.decodeIfPresent(String.self, forKey: .holdout) ?? Self.defaultHoldout
        regressionPercent = try container.decodeIfPresent(Int.self, forKey: .regressionPercent) ?? Self.defaultRegressionPercent
        minimumConfidence = try container.decodeIfPresent(Int.self, forKey: .minimumConfidence) ?? Self.defaultMinimumConfidence
    }
}
