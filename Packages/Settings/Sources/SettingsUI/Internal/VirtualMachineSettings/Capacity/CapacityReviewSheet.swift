import HistoryDomain
import HistoryUI
import SwiftUI
import VirtualMachineDomain

/// The sheet's sections. A later section adds a case here and a branch in `CapacityReviewSheet.body`.
enum CapacityReviewTab: CaseIterable, Identifiable {
    case overview
    case memory
    case storage
    case history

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
        case .history:
            L10n.Settings.Capacity.Tab.history
        }
    }
}

/// Explains the estimate and offers a mix that fits. Nothing is saved until Use is pressed, and saving
/// changes only the two counts; each pool's next start still runs the admission's own check.
/// The title, section picker and footer stay fixed; only the section's content scrolls.
struct CapacityReviewSheet: View {
    let estimate: CapacityEstimate
    let allocation: AllocationReview?
    let onUse: (_ macOS: Int, _ linux: Int) -> Void

    @Environment(\.dismiss) private var dismiss
    /// Absent only where no history is provided, as in a host that renders the sheet alone.
    @Environment(JobHistory.self) private var history: JobHistory?
    @State private var tab: CapacityReviewTab
    @State private var macOSCount: Int?

    init(
        estimate: CapacityEstimate,
        tab: CapacityReviewTab = .overview,
        allocation: AllocationReview? = nil,
        onUse: @escaping (_ macOS: Int, _ linux: Int) -> Void
    ) {
        self.estimate = estimate
        self.allocation = allocation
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
            VStack(alignment: .leading, spacing: 8) {
                Text(L10n.Settings.Capacity.title)
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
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
            .padding(.bottom, 4)
            Group {
                switch tab {
                case .overview:
                    CapacityOverview(estimate: estimate)
                case .memory:
                    CapacityMemoryDetail(memory: estimate.memory)
                case .storage:
                    CapacityStorageDetail(estimate: estimate)
                case .history:
                    ScrollView {
                        if let history {
                            JobHistoryView(history: history, allocation: allocation)
                        } else {
                            Text(L10n.Settings.Capacity.Tab.history)
                                .foregroundStyle(.secondary)
                                .padding(20)
                        }
                    }
                }
            }
            .frame(maxHeight: .infinity)
            Divider()
            Group {
                if tab == .history {
                    historyFooter
                } else {
                    footer
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
        }
        .frame(width: 600, height: 440)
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

    /// History saves through its own review, so the estimate's mix and Use stay out of it, and its
    /// Return and Escape belong to that review.
    var historyFooter: some View {
        HStack {
            Spacer()
            Button(L10n.Settings.Capacity.close) {
                dismiss()
            }
        }
    }

    var footer: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Picker(L10n.Settings.Capacity.macosCount, selection: Binding(get: { selectedMacOSCount }, set: { macOSCount = $0 })) {
                    ForEach(0 ... (estimate.maximumCounts[.macOS] ?? 0), id: \.self) { count in
                        Text("\(count)").tag(count)
                    }
                }
                .pickerStyle(.segmented)
                .fixedSize()
                Text(CapacityText.linuxFit(fit, in: estimate, macOSCount: selectedMacOSCount))
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack {
                Spacer()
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
                    .accessibilityHidden(true)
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
                Text(CapacityText.breakdown(usage))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Text(CapacityText.amount(usage.needed, of: usage.resource)).monospacedDigit()
            Text(CapacityText.amount(usage.available, of: usage.resource)).monospacedDigit()
            Text(CapacityText.signedAmount(usage.remaining, of: usage.resource))
                .monospacedDigit()
                .foregroundStyle(usage.remaining < 0 ? Color.orange : Color.primary)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(CapacityText.resourceName(usage.resource))
        .accessibilityValue([
            L10n.Settings.Capacity.Column.needed + " " + CapacityText.amount(usage.needed, of: usage.resource),
            L10n.Settings.Capacity.Column.available + " " + CapacityText.amount(usage.available, of: usage.resource),
            L10n.Settings.Capacity.Column.remaining + " " + CapacityText.signedAmount(usage.remaining, of: usage.resource),
            isFirstExhausted ? L10n.Settings.Capacity.firstExhausted : nil
        ].compactMap { $0 }.joined(separator: ", "))
    }
}

private struct CapacityMemoryDetail: View {
    let memory: MemoryEstimate

    var body: some View {
        Form {
            Section {
                LabeledContent(L10n.Settings.Capacity.Memory.swapUsed, value: optional(memory.swapUsedBytes))
                LabeledContent(L10n.Settings.Capacity.Memory.swapGrowth, value: CapacityText.gib(memory.swapGrowthAllowanceBytes))
                LabeledContent(L10n.Settings.Capacity.Memory.startupNeed) {
                    Text(memory.startupFreeBytes.map {
                        L10n.Settings.Capacity.Memory.ofFree(CapacityText.gib(memory.startupHeadroomBytes + memory.swapGrowthAllowanceBytes), CapacityText.gib($0))
                    } ?? CapacityText.gib(memory.startupHeadroomBytes + memory.swapGrowthAllowanceBytes))
                }
            } header: {
                Text(L10n.Settings.Capacity.Memory.swap)
            } footer: {
                Text(L10n.Settings.Capacity.Memory.swapFooter)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            Section(L10n.Settings.Capacity.Memory.section) {
                LabeledContent(
                    L10n.Settings.Capacity.Memory.budget,
                    value: L10n.Settings.Capacity.Memory.budgetValue(CapacityText.gib(memory.conservativeBudgetBytes), CapacityText.gib(memory.physicalBytes))
                )
                LabeledContent(L10n.Settings.Capacity.Memory.guests, value: optional(memory.guestBytes))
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
            Section {
                ForEach(missing.map(CapacityText.hold), id: \.self) { reason in
                    Text(L10n.Settings.Capacity.Storage.missing(reason))
                        .foregroundStyle(.orange)
                }
                ForEach(Array(storage.scopes.enumerated()), id: \.offset) { _, scope in
                    LabeledContent(CapacityText.resourceName(scope.resource)) {
                        Text(scopeValue(scope))
                            .monospacedDigit()
                            .foregroundStyle(scope.remaining < 0 ? Color.orange : Color.secondary)
                    }
                }
            } header: {
                Text(L10n.Settings.Capacity.Storage.free)
            } footer: {
                Group {
                    if storage.isShared {
                        Text(L10n.Settings.Capacity.Storage.shared(
                            CapacityText.gib(storage.virtualMachineDemandBytes),
                            CapacityText.gib(storage.startupDemandBytes),
                            CapacityText.gib(storage.virtualMachineDemandBytes + storage.startupDemandBytes)
                        ))
                    } else if missing.isEmpty {
                        Text(L10n.Settings.Capacity.Storage.separate)
                    }
                }
                .font(.footnote)
                .foregroundStyle(.secondary)
            }
            Section {
                ForEach(RunnerPool.allCases) { pool in
                    LabeledContent(L10n.Settings.Capacity.Storage.pool(pool.title)) {
                        Text(L10n.Settings.Capacity.Storage.perGuest(
                            storage.guestCounts[pool.guestOS] ?? 0,
                            CapacityText.gib(storage.perGuestBytes[pool.guestOS] ?? 0)
                        ) + " = " + CapacityText.gib(storage.growth[pool.guestOS] ?? 0))
                        .monospacedDigit()
                    }
                }
                LabeledContent(L10n.Settings.Capacity.Storage.cache, value: CapacityText.gib(storage.cacheGrowthBytes))
                LabeledContent(L10n.Settings.Capacity.Storage.heldFree, value: CapacityText.gib(storage.heldFreeBytes))
                LabeledContent(L10n.Settings.Capacity.Storage.vmTotal, value: CapacityText.gib(storage.virtualMachineDemandBytes))
                    .fontWeight(.semibold)
            } header: {
                Text(L10n.Settings.Capacity.Storage.vmNeeds)
            }
            Section {
                LabeledContent(L10n.Settings.Capacity.Storage.startupHeadroom, value: CapacityText.gib(storage.startupHeadroomBytes))
                LabeledContent(L10n.Settings.Capacity.Storage.swap, value: CapacityText.gib(storage.swapGrowthAllowanceBytes))
                LabeledContent(L10n.Settings.Capacity.Storage.startupTotal, value: CapacityText.gib(storage.startupDemandBytes))
                    .fontWeight(.semibold)
            } header: {
                Text(L10n.Settings.Capacity.Storage.startupNeeds)
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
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
        let value = L10n.Settings.Capacity.Storage.needValue(CapacityText.gib(scope.needed), CapacityText.gib(scope.available))
        guard scope.remaining < 0 else {
            return value
        }
        return value + " · " + L10n.Settings.Capacity.Storage.short(CapacityText.gib(UInt64(-scope.remaining)))
    }
}
