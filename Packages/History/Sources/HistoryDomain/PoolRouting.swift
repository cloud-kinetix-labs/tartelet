import VirtualMachineDomain

/// Which GitHub jobs a pool can take: those whose requested labels it advertises, or any job one of
/// its own runners ran. Labels compare case-insensitively, as GitHub matches them.
public struct PoolRouting: Equatable, Sendable {
    public let pool: RunnerPool
    public let labels: Set<String>
    public let runnerNamePrefix: String

    public init(pool: RunnerPool, labels: Set<String>, runnerNamePrefix: String) {
        self.pool = pool
        self.labels = Set(labels.map { $0.lowercased() })
        self.runnerNamePrefix = runnerNamePrefix
    }

    /// Mirrors how the runner registers: comma-separated labels plus GitHub's defaults unless they
    /// are disabled, and runners named `<custom name> <n>` or `<template>-<n>`.
    public static func configured(
        pool: RunnerPool,
        labels: String,
        disableDefaultLabels: Bool,
        runnerName: String,
        templateName: String
    ) -> PoolRouting {
        var advertised = Set(labels.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty })
        if !disableDefaultLabels {
            advertised.formUnion(["self-hosted", pool == .macOS ? "macOS" : "Linux", "ARM64"])
        }
        let customName = runnerName.trimmingCharacters(in: .whitespaces)
        return PoolRouting(
            pool: pool,
            labels: advertised,
            runnerNamePrefix: customName.isEmpty ? templateName + "-" : customName + " "
        )
    }

    public func ownsRunner(named name: String) -> Bool {
        guard name.hasPrefix(runnerNamePrefix) else {
            return false
        }
        let index = name.dropFirst(runnerNamePrefix.count)
        return !index.isEmpty && index.allSatisfy(\.isNumber)
    }

    public func isEligible(labels requested: [String]) -> Bool {
        requested.allSatisfy { labels.contains($0.lowercased()) }
    }
}
