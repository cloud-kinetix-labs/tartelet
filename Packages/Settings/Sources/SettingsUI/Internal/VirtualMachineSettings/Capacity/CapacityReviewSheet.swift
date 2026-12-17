import SwiftUI
import VirtualMachineDomain

enum CapacityReviewTab: CaseIterable, Identifiable {
    case overview
    case memory
    case storage

    var id: Self {
        self
    }

    var title: String {
        switch self {
        case .overview:
            L10n.Settings.Capacity.Tab.overview
        case .memory:
            L10n.Settings.Capacity.Tab.memory
        case .storage:
            L10n.Settings.Capacity.Tab.storage
        }
    }
}

/// Explains the estimate and offers a mix that fits. Nothing is saved until Use is pressed, and saving
/// changes only the two counts; each pool's next start still runs the admission's own check.
struct CapacityReviewSheet: View {
    let estimate: CapacityEstimate
    let onUse: (_ macOS: Int, _ linux: Int) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var tab: CapacityReviewTab
    @State private var macOSCount: Int?

    init(estimate: CapacityEstimate, tab: CapacityReviewTab = .overview, onUse: @escaping (_ macOS: Int, _ linux: Int) -> Void) {
        self.estimate = estimate
        self.onUse = onUse
        _tab = State(initialValue: tab)
    }

    private var selectedMacOSCount: Int {
        macOSCount ?? estimate.counts[.macOS] ?? 0
    }

    private var fit: CapacityEstimate.LinuxFit {
        estimate.linuxFit(macOSCount: selectedMacOSCount)
    }

    private var suggestion: (macOS: Int, linux: Int)? {
        guard case let .fits(linux, _) = fit else {
            return nil
        }
        return (selectedMacOSCount, linux)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                Text(L10n.Settings.Capacity.title)
                    .font(.headline)
                Picker(L10n.Settings.Capacity.title, selection: $tab) {
                    ForEach(CapacityReviewTab.allCases) { tab in
                        Text(tab.title).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                Text(hostSummary)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .padding([.horizontal, .top], 20)
            .padding(.bottom, 8)
            Group {
                switch tab {
                case .overview:
                    CapacityOverview(estimate: estimate)
                case .memory:
                    CapacityMemoryDetail(memory: estimate.memory)
                case .storage:
                    CapacityStorageDetail(estimate: estimate)
                }
            }
            .frame(maxHeight: .infinity)
            Divider()
            footer
                .padding(16)
        }
        .frame(width: 600, height: 420)
    }
}

private extension CapacityReviewSheet {
    var hostSummary: String {
        let snapshot = estimate.reading.snapshot
        var summary = L10n.Settings.Capacity.host(
            snapshot.physicalCPUCount,
            CapacityText.gib(snapshot.physicalMemoryBytes),
            CapacityText.pressure(snapshot.memoryPressure)
        )
        if let count = estimate.externalGuestCount, count > 0 {
            summary += " · " + L10n.Settings.Capacity.Host.external(count)
        }
        return summary
    }

    var footer: some View {
        HStack(alignment: .center, spacing: 12) {
            Picker(L10n.Settings.Capacity.macosCount, selection: Binding(get: { selectedMacOSCount }, set: { macOSCount = $0 })) {
                ForEach(0 ... (estimate.maximumCounts[.macOS] ?? 0), id: \.self) { count in
                    Text("\(count)").tag(count)
                }
            }
            .pickerStyle(.segmented)
            .fixedSize()
            Text(CapacityText.linuxFit(fit, in: estimate, macOSCount: selectedMacOSCount))
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button(L10n.Settings.Capacity.cancel, role: .cancel) {
                dismiss()
            }
            .keyboardShortcut(.cancelAction)
            Button(L10n.Settings.Capacity.use(CapacityText.counts(macOS: selectedMacOSCount, linux: suggestion?.linux ?? estimate.counts[.linux] ?? 0))) {
                if let suggestion {
                    onUse(suggestion.macOS, suggestion.linux)
                }
                dismiss()
            }
            .keyboardShortcut(.defaultAction)
            .disabled(suggestion == nil || suggestion.map { $0 == (estimate.counts[.macOS] ?? 0, estimate.counts[.linux] ?? 0) } == true)
        }
    }
}

private struct CapacityOverview: View {
    let estimate: CapacityEstimate

    var body: some View {
        let exhausted = estimate.firstExhausted?.resource
        Form {
            Section {
                Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 10) {
                    GridRow {
                        Text(L10n.Settings.Capacity.Column.resource)
                        Text(L10n.Settings.Capacity.Column.needed).gridColumnAlignment(.trailing)
                        Text(L10n.Settings.Capacity.Column.available).gridColumnAlignment(.trailing)
                        Text(L10n.Settings.Capacity.Column.remaining).gridColumnAlignment(.trailing)
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    ForEach(Array(estimate.usage.enumerated()), id: \.offset) { _, usage in
                        CapacityUsageRow(usage: usage, isFirstExhausted: usage.resource == exhausted)
                    }
                }
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(estimate.conditions.map(CapacityText.hold), id: \.self) { Text($0) }
                    Text(L10n.Settings.Capacity.Overview.footer)
                }
                .font(.footnote)
                .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

private struct CapacityUsageRow: View {
    let usage: ResourceUsage
    let isFirstExhausted: Bool

    var body: some View {
        GridRow(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(CapacityText.resourceName(usage.resource))
                    if isFirstExhausted {
                        Text(L10n.Settings.Capacity.firstExhausted)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.orange)
                    }
                }
                Text(L10n.Settings.Capacity.breakdown(
                    CapacityText.amount(usage.reserved, of: usage.resource),
                    CapacityText.amount(usage.external, of: usage.resource),
                    CapacityText.amount(usage.committed, of: usage.resource),
                    CapacityText.amount(usage.proposed, of: usage.resource)
                ))
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            Text(CapacityText.amount(usage.needed, of: usage.resource)).monospacedDigit()
            Text(CapacityText.amount(usage.available, of: usage.resource)).monospacedDigit()
            Text(CapacityText.signedAmount(usage.remaining, of: usage.resource))
                .monospacedDigit()
                .foregroundStyle(usage.remaining < 0 ? Color.orange : Color.primary)
        }
        .accessibilityElement(children: .combine)
    }
}

private struct CapacityMemoryDetail: View {
    let memory: MemoryEstimate

    var body: some View {
        Form {
            Section(L10n.Settings.Capacity.Memory.section) {
                LabeledContent(L10n.Settings.Capacity.Memory.physical, value: CapacityText.gib(memory.physicalBytes))
                LabeledContent(L10n.Settings.Capacity.Memory.reserve, value: CapacityText.gib(memory.reserveBytes))
                LabeledContent(L10n.Settings.Capacity.Memory.budget, value: CapacityText.gib(memory.conservativeBudgetBytes))
                LabeledContent(L10n.Settings.Capacity.Memory.guests, value: optional(memory.guestBytes))
            }
            Section {
                LabeledContent(L10n.Settings.Capacity.Memory.swapUsed, value: optional(memory.swapUsedBytes))
                LabeledContent(L10n.Settings.Capacity.Memory.swapGrowth, value: CapacityText.gib(memory.swapGrowthAllowanceBytes))
                LabeledContent(L10n.Settings.Capacity.Memory.startupHeadroom, value: CapacityText.gib(memory.startupHeadroomBytes))
                LabeledContent(L10n.Settings.Capacity.Memory.startupFree, value: optional(memory.startupFreeBytes))
            } header: {
                Text(L10n.Settings.Capacity.Memory.swap)
            } footer: {
                Text(L10n.Settings.Capacity.Memory.swapFooter)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            Section {
                ForEach(memory.scenarios, id: \.percent) { scenario in
                    LabeledContent {
                        Text(scenario.isTested ? L10n.Settings.Capacity.Memory.used : L10n.Settings.Capacity.Memory.untested)
                            .foregroundStyle(scenario.isTested ? Color.secondary : Color.orange)
                    } label: {
                        Text(scenario.isTested ? L10n.Settings.Capacity.Memory.conservative : L10n.Settings.Capacity.Memory.overcommit(scenario.percent))
                        Text(L10n.Settings.Capacity.Memory.scenarioDetail(
                            CapacityText.gib(scenario.virtualMachineBudgetBytes),
                            CapacityText.gib(scenario.startupAllowanceBytes)
                        ))
                    }
                }
            } header: {
                Text(L10n.Settings.Capacity.Memory.scenarios)
            } footer: {
                Text(L10n.Settings.Capacity.Memory.scenariosFooter)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private func optional(_ bytes: UInt64?) -> String {
        bytes.map(CapacityText.gib) ?? L10n.Settings.Capacity.Memory.unknown
    }
}

private struct CapacityStorageDetail: View {
    let estimate: CapacityEstimate

    var body: some View {
        let storage = estimate.storage
        let missing = estimate.conditions.filter {
            switch $0 {
            case .missingVolume, .inventoryUnknown:
                true
            default:
                false
            }
        }
        Form {
            Section(L10n.Settings.Capacity.Storage.growth) {
                ForEach(RunnerPool.allCases) { pool in
                    LabeledContent(L10n.Settings.Capacity.Storage.pool(pool.title), value: CapacityText.gib(storage.growth[pool.guestOS] ?? 0))
                }
                LabeledContent(L10n.Settings.Capacity.Storage.cache, value: CapacityText.gib(storage.cacheGrowthBytes))
                LabeledContent(L10n.Settings.Capacity.Storage.heldFree, value: CapacityText.gib(storage.heldFreeBytes))
                LabeledContent(L10n.Settings.Capacity.Storage.vmTotal, value: CapacityText.gib(storage.virtualMachineDemandBytes))
                    .fontWeight(.semibold)
            }
            Section(L10n.Settings.Capacity.Storage.startup) {
                LabeledContent(L10n.Settings.Capacity.Storage.startupHeadroom, value: CapacityText.gib(storage.startupHeadroomBytes))
                LabeledContent(L10n.Settings.Capacity.Storage.swap, value: CapacityText.gib(storage.swapGrowthAllowanceBytes))
                LabeledContent(L10n.Settings.Capacity.Storage.startupTotal, value: CapacityText.gib(storage.startupDemandBytes))
                    .fontWeight(.semibold)
            }
            Section {
                if !missing.isEmpty {
                    ForEach(missing.map(CapacityText.hold), id: \.self) { reason in
                        Text(L10n.Settings.Capacity.Storage.missing(reason))
                            .foregroundStyle(.orange)
                    }
                }
                ForEach(Array(storage.scopes.enumerated()), id: \.offset) { _, scope in
                    LabeledContent(CapacityText.resourceName(scope.resource)) {
                        Text(scopeValue(scope))
                            .monospacedDigit()
                            .foregroundStyle(scope.remaining < 0 ? Color.orange : Color.secondary)
                    }
                }
            } header: {
                Text(L10n.Settings.Capacity.Storage.backing)
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    if let shared = sharedDevice(storage) {
                        Text(L10n.Settings.Capacity.Storage.shared(shared))
                    } else if missing.isEmpty {
                        Text(L10n.Settings.Capacity.Storage.separate)
                    }
                    if storage.unmeasuredRunningGuests > 0 {
                        Text(L10n.Settings.Capacity.Storage.unmeasured(storage.unmeasuredRunningGuests))
                    }
                    Text(L10n.Settings.Capacity.Storage.footer)
                }
                .font(.footnote)
                .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private func scopeValue(_ scope: ResourceUsage) -> String {
        [
            L10n.Settings.Capacity.Column.needed + " " + CapacityText.gib(scope.needed),
            L10n.Settings.Capacity.Column.available + " " + CapacityText.gib(scope.available),
            L10n.Settings.Capacity.Column.remaining + " " + CapacityText.gib(signed: scope.remaining)
        ].joined(separator: " · ")
    }

    private func sharedDevice(_ storage: StorageEstimate) -> String? {
        guard storage.isShared else {
            return nil
        }
        return storage.scopes.lazy.compactMap { scope -> String? in
            guard case let .storage(device, roles) = scope.resource, roles.contains(.startup), roles.contains(.virtualMachines) else {
                return nil
            }
            return device
        }.first
    }
}
