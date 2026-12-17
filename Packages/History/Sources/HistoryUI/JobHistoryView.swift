import HistoryDomain
import SwiftUI
import VirtualMachineDomain

/// The History pane: status, demand and guest evidence per pool, sampled resource peaks and what
/// evidence is missing. Shown as a scrolling tab of the capacity review sheet. With an
/// `AllocationReview`, Check allocation replays the history on demand.
public struct JobHistoryView: View {
    private let history: JobHistory
    private let allocation: AllocationReview?
    @State private var showsAllocation = false

    public init(history: JobHistory, allocation: AllocationReview? = nil) {
        self.history = history
        self.allocation = allocation
    }

    public var body: some View {
        Group {
            if showsAllocation, let allocation {
                AllocationReviewView(review: allocation) { showsAllocation = false }
            } else {
                JobHistoryContent(
                    report: history.report,
                    isImporting: history.isImporting,
                    storageProblem: history.storageProblem,
                    onCheckAllocation: allocation.map { _ in { showsAllocation = true } }
                ) {
                    Task {
                        await history.importJobs()
                    }
                }
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .task {
            await history.load()
        }
    }
}

public struct JobHistoryContent: View {
    let report: JobHistoryReport
    let isImporting: Bool
    let storageProblem: String?
    let onCheckAllocation: (() -> Void)?
    let onImport: () -> Void

    public init(
        report: JobHistoryReport,
        isImporting: Bool,
        storageProblem: String?,
        onCheckAllocation: (() -> Void)? = nil,
        onImport: @escaping () -> Void
    ) {
        self.report = report
        self.isImporting = isImporting
        self.storageProblem = storageProblem
        self.onCheckAllocation = onCheckAllocation
        self.onImport = onImport
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            Text(HistoryFormat.coverage(report))
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            poolTable
            Text("Waits run from job creation to start, a proxy for when a job became eligible.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            guestTable
            Text(HistoryFormat.resources(report.resources))
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityLabel(HistoryFormat.resources(report.resources))
            missingEvidence
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }
}

private extension JobHistoryContent {
    var header: some View {
        HStack(alignment: .firstTextBaseline) {
            Label {
                Text(HistoryFormat.title(report.state)).font(.headline)
            } icon: {
                Image(systemName: HistoryFormat.symbol(report.state))
                    .foregroundStyle(HistoryFormat.tint(report.state))
            }
            Spacer()
            if isImporting {
                ProgressView()
                    .controlSize(.small)
                    .accessibilityLabel("Importing")
            }
            if let onCheckAllocation {
                Button("Check allocation", action: onCheckAllocation)
                    .disabled(isImporting)
                    .help("Replays this history through each mix the host fits. Nothing changes until you review and save.")
            }
            Button("Import from GitHub", action: onImport)
                .disabled(isImporting)
                .help("Reads job timing for the repositories this GitHub app can see. Requires Actions read access.")
        }
    }

    var poolTable: some View {
        Grid(alignment: .trailing, horizontalSpacing: 14, verticalSpacing: 6) {
            GridRow {
                Text("Pool").gridColumnAlignment(.leading)
                Text("Jobs")
                Text("Runner h")
                Text("Median wait")
                Text("90th pct")
                Text("Cancelled h")
                Text("Available h")
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .accessibilityHidden(true)
            Divider()
            ForEach(report.pools, id: \.pool) { pool in
                GridRow {
                    Text(pool.pool.title).fontWeight(.medium)
                    Text(HistoryFormat.jobs(pool))
                    Text(HistoryFormat.hours(pool.runnerSeconds))
                    Text(HistoryFormat.wait(pool.medianDelay))
                    Text(HistoryFormat.wait(pool.p90Delay))
                    Text(HistoryFormat.hours(pool.cancelledSeconds))
                    Text(pool.availability.map { HistoryFormat.hours($0.guestSeconds) } ?? "—")
                }
                .monospacedDigit()
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(HistoryFormat.spoken(pool))
            }
        }
    }

    /// Medians per guest from this host's own lifecycle events. Ready means the runner acknowledged
    /// its launch; only a job GitHub assigns proves it registered.
    var guestTable: some View {
        Grid(alignment: .trailing, horizontalSpacing: 14, verticalSpacing: 6) {
            GridRow {
                Text("Guests").gridColumnAlignment(.leading)
                Text("Starts")
                Text("Provision")
                Text("Ready")
                Text("Recycle")
                Text("Unconfirmed")
                Text("Down h")
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .accessibilityHidden(true)
            Divider()
            ForEach(report.pools, id: \.pool) { pool in
                let availability = pool.availability
                GridRow {
                    Text(pool.pool.title).fontWeight(.medium)
                    Text(availability.map { "\($0.guestStarts)" } ?? "—")
                    Text(HistoryFormat.wait(availability?.medianProvisioning))
                    Text(HistoryFormat.wait(availability?.medianReadiness))
                    Text(HistoryFormat.wait(availability?.medianRecycle))
                    Text(availability.map { "\($0.unconfirmedLaunches)" } ?? "—")
                    Text(availability.map { HistoryFormat.hours($0.offlineSeconds) } ?? "—")
                }
                .monospacedDigit()
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(HistoryFormat.spokenGuests(pool))
            }
        }
    }

    @ViewBuilder
    var missingEvidence: some View {
        let items = (storageProblem.map { [$0] } ?? []) + report.gaps.map(HistoryFormat.gap)
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                Text("Missing evidence").font(.subheadline.weight(.semibold))
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(items, id: \.self) { item in
                        Label(item, systemImage: "exclamationmark.circle")
                            .font(.callout)
                            .labelStyle(GapLabelStyle())
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .accessibilityElement(children: .contain)
        }
    }
}

private struct GapLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            configuration.icon.foregroundStyle(.orange).accessibilityHidden(true)
            configuration.title.fixedSize(horizontal: false, vertical: true)
        }
    }
}
