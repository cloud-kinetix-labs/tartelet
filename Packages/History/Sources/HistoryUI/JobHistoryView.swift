import HistoryDomain
import SwiftUI
import VirtualMachineDomain

/// The History pane: status, one row per pool and what evidence is missing. Sized for the
/// 650 × 450 settings window. Importing is the only action; replay arrives with recommendations.
public struct JobHistoryView: View {
    private let history: JobHistory

    public init(history: JobHistory) {
        self.history = history
    }

    public var body: some View {
        JobHistoryContent(
            report: history.report,
            isImporting: history.isImporting,
            storageProblem: history.storageProblem
        ) {
            Task {
                await history.importJobs()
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
    let onImport: () -> Void

    public init(report: JobHistoryReport, isImporting: Bool, storageProblem: String?, onImport: @escaping () -> Void) {
        self.report = report
        self.isImporting = isImporting
        self.storageProblem = storageProblem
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
            Text("Waits run from job creation to start, a proxy for when a job became eligible. Resource peaks are not measured yet.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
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

    @ViewBuilder
    var missingEvidence: some View {
        let items = (storageProblem.map { [$0] } ?? []) + report.gaps.map(HistoryFormat.gap)
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                Text("Missing evidence").font(.subheadline.weight(.semibold))
                ScrollView {
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(items, id: \.self) { item in
                            Label(item, systemImage: "exclamationmark.circle")
                                .font(.callout)
                                .labelStyle(GapLabelStyle())
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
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
