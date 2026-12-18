import HistoryDomain
import Observation
import SettingsDomain
import SwiftUI
import VirtualMachineDomain

/// Reads the host and the admission's reservations without reserving, starting or changing anything.
public typealias HostCapacityReader = @Sendable ([RunnerPool: String]) async throws -> HostCapacityReading

enum CapacityReadingState: Equatable {
    case reading
    case read(HostCapacityReading)
    case failed(String)

    /// A read that fails while the review sheet is open keeps the reading the sheet shows. Replacing it would empty the
    /// sheet, which has no way to close itself without one; the next read after it closes reports the failure.
    func afterFailedRead(_ reason: String, sheetIsOpen: Bool) -> Self {
        if sheetIsOpen, case .read = self {
            return self
        }
        return .failed(reason)
    }
}

/// The compact estimate above the pool rows. Counts are recomputed as they change; the host is reread
/// when a template changes and every 30 seconds while the tab is open.
struct CapacityEstimateSection<SettingsStoreType: SettingsStore & Observable>: View {
    @Bindable var settingsStore: SettingsStoreType
    let readCapacity: HostCapacityReader
    let maximumCounts: [RunnerPool: Int]

    @State private var state = CapacityReadingState.reading
    @State private var isReviewing = false
    @State private var allocation: AllocationReview?
    @Environment(JobHistory.self) private var history: JobHistory?

    private var counts: [RunnerPool: Int] {
        Dictionary(uniqueKeysWithValues: RunnerPool.allCases.map { ($0, settingsStore[pool: $0, \.numberOfVirtualMachines]) })
    }

    private var templates: [RunnerPool: String] {
        var templates: [RunnerPool: String] = [:]
        for pool in RunnerPool.allCases {
            if case let .virtualMachine(name) = settingsStore[pool: pool, \.virtualMachine] {
                templates[pool] = name
            }
        }
        return templates
    }

    private var estimate: CapacityEstimate? {
        guard case let .read(reading) = state else {
            return nil
        }
        return CapacityEstimate(reading: reading, counts: counts, maximumCounts: maximumCounts)
    }

    var body: some View {
        Section {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                summary
                Spacer(minLength: 12)
                Button(L10n.Settings.Capacity.review) {
                    allocation = history.map(allocationReview)
                    isReviewing = true
                }
                .disabled(estimate == nil)
            }
        } header: {
            Text(L10n.Settings.Capacity.title)
        }
        .task(id: templates) {
            while !Task.isCancelled {
                await read()
                try? await Task.sleep(for: .seconds(30))
            }
        }
        .sheet(isPresented: $isReviewing) {
            if let estimate {
                CapacityReviewSheet(estimate: estimate, allocation: allocation) { macOS, linux in
                    settingsStore.useCounts([.macOS: macOS, .linux: linux])
                }
                .environment(history)
            }
        }
    }
}

private extension CapacityEstimateSection {
    @ViewBuilder
    var summary: some View {
        switch state {
        case .reading:
            Label {
                Text(L10n.Settings.Capacity.reading)
            } icon: {
                ProgressView().controlSize(.small)
            }
        case let .failed(reason):
            CapacitySummaryLabel(
                symbol: "exclamationmark.triangle.fill",
                tint: .orange,
                headline: L10n.Settings.Capacity.unavailable,
                details: [reason]
            )
        case .read:
            if let estimate {
                CapacitySummaryLabel(estimate: estimate)
            }
        }
    }

}

extension CapacityEstimateSection {
    /// Advice for this sheet only. It reads the saved counts, templates and host afresh at every step,
    /// and saving writes both counts for each pool's next start.
    func allocationReview(_ history: JobHistory) -> AllocationReview {
        AllocationReview(
            history: { history.allocationHistory() },
            currentCounts: { RunnerMix(macOS: counts[.macOS] ?? 0, linux: counts[.linux] ?? 0) },
            limits: { maximumCounts.mapValues { 0 ... $0 } },
            readCapacity: { AllocationCapacity(try await readCapacity(templates)) },
            save: { mix in settingsStore.useCounts([.macOS: mix.macOS, .linux: mix.linux]) }
        )
    }
}

private extension CapacityEstimateSection {
    @MainActor
    func read() async {
        do {
            state = .read(try await readCapacity(templates))
        } catch is CancellationError {
            return
        } catch {
            state = state.afterFailedRead(error.localizedDescription, sheetIsOpen: isReviewing)
        }
    }
}

struct CapacitySummaryLabel: View {
    let symbol: String
    let tint: Color
    let headline: String
    let details: [String]

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: symbol)
                .foregroundStyle(tint)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(headline)
                    .fontWeight(.semibold)
                ForEach(details, id: \.self) { detail in
                    Text(detail)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }
}

extension CapacitySummaryLabel {
    init(estimate: CapacityEstimate) {
        let macOS = estimate.counts[.macOS] ?? 0
        let linux = estimate.counts[.linux] ?? 0
        let mix = CapacityText.counts(macOS: macOS, linux: linux)
        let conditions = estimate.conditions.map(CapacityText.hold)
        if estimate.reading.templates.isEmpty {
            self.init(
                symbol: "questionmark.circle.fill",
                tint: .secondary,
                headline: L10n.Settings.Capacity.noTemplate,
                details: [Self.hostCapacity(estimate)] + conditions
            )
            return
        }
        guard let decision = estimate.decision else {
            let pool = RunnerPool.allCases.first { (estimate.counts[$0] ?? 0) > 0 && estimate.reading.templates[$0] == nil } ?? .linux
            self.init(
                symbol: "questionmark.circle.fill",
                tint: .secondary,
                headline: L10n.Settings.Capacity.templateMissing(pool.title),
                details: conditions
            )
            return
        }
        if let shortfall = estimate.firstExhausted {
            // One line under the headline keeps both pool rows in view at the default window size.
            let details = [CapacityText.shortfall(shortfall) + " " + Self.offer(estimate, macOSCount: macOS)]
            self.init(
                symbol: "exclamationmark.triangle.fill",
                tint: .orange,
                headline: L10n.Settings.Capacity.doesNotFit(mix),
                details: details + conditions.filter { !details.contains($0) }
            )
        } else if case .hold = decision {
            self.init(symbol: "pause.circle.fill", tint: .orange, headline: L10n.Settings.Capacity.onHold, details: conditions)
        } else if macOS + linux == 0 {
            self.init(symbol: "circle.dashed", tint: .secondary, headline: L10n.Settings.Capacity.nothingToStart, details: conditions)
        } else {
            self.init(
                symbol: "checkmark.circle.fill",
                tint: .green,
                headline: L10n.Settings.Capacity.fits(mix),
                details: [Self.uses(estimate)].compactMap { $0 } + conditions
            )
        }
    }

    private static func offer(_ estimate: CapacityEstimate, macOSCount macOS: Int) -> String {
        let fit = estimate.linuxFit(macOSCount: macOS)
        if case let .fits(suggested, _) = fit {
            return L10n.Settings.Capacity.offer(CapacityText.counts(macOS: macOS, linux: suggested))
        } else if let fewer = (0 ..< macOS).reversed().lazy.compactMap({ count -> (Int, Int)? in
            guard case let .fits(suggested, _) = estimate.linuxFit(macOSCount: count) else {
                return nil
            }
            return (count, suggested)
        }).first {
            return L10n.Settings.Capacity.offer(CapacityText.counts(macOS: fewer.0, linux: fewer.1))
        } else {
            return CapacityText.linuxFit(fit, in: estimate, macOSCount: macOS)
        }
    }

    private static func uses(_ estimate: CapacityEstimate) -> String? {
        let usage = estimate.usage
        guard let cpu = usage.first(where: { $0.resource == .cpu }), let memory = usage.first(where: { $0.resource == .memory }) else {
            return nil
        }
        return L10n.Settings.Capacity.uses(
            Int(cpu.managed),
            Int(cpu.available - min(cpu.available, cpu.reserved + cpu.external)),
            CapacityText.gib(memory.managed),
            CapacityText.gib(memory.available - min(memory.available, memory.reserved + memory.external))
        )
    }

    /// The host without any guest count: what guests may use, what they use now, and the free space
    /// the policy budgets against.
    private static func hostCapacity(_ estimate: CapacityEstimate) -> String {
        let snapshot = estimate.reading.snapshot
        let usage = estimate.usage
        let cpu = usage.first { $0.resource == .cpu }
        let memory = usage.first { $0.resource == .memory }
        var parts: [String] = []
        if let cpu, let memory {
            parts.append(L10n.Settings.Capacity.guestsUse(
                Int(cpu.external + cpu.committed),
                Int(cpu.available - min(cpu.available, cpu.reserved)),
                CapacityText.gib(memory.external + memory.committed),
                CapacityText.gib(memory.available - min(memory.available, memory.reserved))
            ))
        } else {
            parts.append(L10n.Settings.Capacity.host(
                snapshot.physicalCPUCount,
                CapacityText.gib(snapshot.physicalMemoryBytes),
                CapacityText.pressure(snapshot.memoryPressure)
            ))
        }
        parts += usage.compactMap { row in
            guard case let .storage(_, roles) = row.resource else {
                return nil
            }
            return L10n.Settings.Capacity.free(CapacityText.gib(row.available), CapacityText.driveName(roles))
        }
        return parts.joined(separator: " · ")
    }
}

extension AllocationCapacity {
    init(_ reading: HostCapacityReading) {
        self.init(policy: reading.policy, snapshot: reading.snapshot, templates: reading.templates, committed: reading.committed)
    }
}
