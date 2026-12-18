import Foundation
import HistoryDomain
import SwiftUI
import VirtualMachineDomain

/// Replay, suggestion and review inside the History pane. Nothing here changes a count until Save, and
/// Save writes both counts for each pool's next start without touching a running guest.
public struct AllocationReviewView: View {
    private let review: AllocationReview
    private let onBack: () -> Void

    public init(review: AllocationReview, onBack: @escaping () -> Void) {
        self.review = review
        self.onBack = onBack
    }

    public var body: some View {
        AllocationContent(phase: review.phase, isWorking: review.isWorking, problem: review.problem) { action in
            switch action {
            case .back:
                review.close()
                onBack()
            case .replay:
                Task { await review.replay() }
            case .review:
                Task { await review.review() }
            case .cancel:
                review.cancel()
            case .save:
                Task { await review.confirm() }
            }
        }
        .task {
            if review.phase == .idle {
                await review.replay()
            }
        }
    }
}

public enum AllocationAction {
    case back
    case replay
    case review
    case cancel
    case save
}

public struct AllocationContent: View {
    let phase: AllocationReview.Phase
    let isWorking: Bool
    let problem: String?
    let onAction: (AllocationAction) -> Void

    public init(phase: AllocationReview.Phase, isWorking: Bool, problem: String?, onAction: @escaping (AllocationAction) -> Void) {
        self.phase = phase
        self.isWorking = isWorking
        self.problem = problem
        self.onAction = onAction
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Button("History", systemImage: "chevron.left") { onAction(.back) }
                    .buttonStyle(.borderless)
                Text(title).font(.headline)
                Spacer()
                if isWorking {
                    ProgressView().controlSize(.small).accessibilityLabel("Working")
                }
            }
            content
            if let problem {
                Label(problem, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

private extension AllocationContent {
    var title: String {
        switch phase {
        case .idle, .replaying:
            "Replaying history"
        case let .advised(advice):
            advice.suggestion == nil ? "Keeping the current counts" : "Suggested mix for the next start"
        case .reviewing:
            "Review before saving"
        case .saved:
            "Saved for the next start"
        }
    }

    @ViewBuilder
    var content: some View {
        switch phase {
        case .idle, .replaying:
            Text("Replaying measured jobs through each mix that fits this host…").foregroundStyle(.secondary)
        case let .advised(advice):
            if let suggestion = advice.suggestion {
                SuggestionView(suggestion: suggestion, isWorking: isWorking) { onAction(.review) }
            } else {
                WithheldView(advice: advice, isWorking: isWorking) { onAction(.replay) }
            }
        case let .reviewing(_, details):
            ReviewDetailsView(details: details, isWorking: isWorking, onCancel: { onAction(.cancel) }, onSave: { onAction(.save) })
        case let .saved(mix):
            Text("""
                Saved \(mix.macOS) macOS and \(mix.linux) Linux guests. Each pool uses its count at its next start, \
                after the usual capacity check. Running guests were not touched.
                """)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct WithheldView: View {
    let advice: AllocationAdvice
    let isWorking: Bool
    let onReplay: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("No change is suggested. Your counts stay \(advice.current.macOS) macOS and \(advice.current.linux) Linux.")
                .font(.callout)
            if !advice.comparisons.isEmpty {
                ComparisonGrid(comparisons: advice.comparisons)
                if advice.assumedAlwaysAvailable {
                    Text("Diagnostic only: the replay assumed both pools were always available.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(Array(advice.reasons.enumerated()), id: \.offset) { _, reason in
                        Label(AllocationFormat.reason(reason), systemImage: "exclamationmark.circle")
                            .font(.callout)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack {
                Spacer()
                Button("Replay again", action: onReplay).disabled(isWorking)
            }
        }
    }
}

private struct ComparisonGrid: View {
    let comparisons: [PoolComparison]

    var body: some View {
        Grid(alignment: .trailing, horizontalSpacing: 14, verticalSpacing: 4) {
            GridRow {
                Text("Pool").gridColumnAlignment(.leading)
                Text("Window")
                Text("Jobs")
                Text("Observed 90th")
                Text("Replayed 90th")
                Text("Miss")
                Text("Allowed")
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            Divider()
            ForEach(Array(comparisons.enumerated()), id: \.offset) { _, row in
                GridRow {
                    Text(row.pool.title).fontWeight(.medium)
                    Text(row.window.rawValue.capitalized)
                    Text("\(row.jobs)")
                    Text(HistoryFormat.wait(row.observedP90))
                    Text(AllocationFormat.wait(row.simulatedP90))
                    Text(AllocationFormat.wait(row.error))
                        .foregroundStyle(row.isWithinLimit ? Color.primary : Color.orange)
                    Text(HistoryFormat.wait(row.errorLimit))
                }
                .monospacedDigit()
            }
        }
        .font(.callout)
    }
}

private struct SuggestionView: View {
    let suggestion: AllocationSuggestion
    let isWorking: Bool
    let onReview: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Grid(alignment: .trailing, horizontalSpacing: 14, verticalSpacing: 4) {
                GridRow {
                    Text("Pool").gridColumnAlignment(.leading)
                    Text("Count")
                    Text("Observed 90th")
                    Text("Replayed now")
                    Text("Projected")
                    Text("")
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                Divider()
                ForEach(suggestion.pools, id: \.pool) { pool in
                    GridRow {
                        Text(pool.pool.title).fontWeight(.medium)
                        Text("\(pool.currentCount) → \(pool.proposedCount)")
                        Text(HistoryFormat.wait(pool.observedP90))
                        Text(HistoryFormat.wait(pool.currentP90))
                        Text(HistoryFormat.wait(pool.projectedP90))
                        Text(pool.isSlower ? "Slower" : "")
                            .foregroundStyle(.orange)
                            .fontWeight(.semibold)
                    }
                    .monospacedDigit()
                }
            }
            .font(.callout)
            Text(AllocationFormat.summary(suggestion))
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
            Text(AllocationFormat.windows(suggestion))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Text("A replay of past jobs, not a promise. Nothing changes until you save.")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Review…", action: onReview)
                    .keyboardShortcut(.defaultAction)
                    .disabled(isWorking)
            }
        }
    }
}

private struct ReviewDetailsView: View {
    let details: AllocationReviewDetails
    let isWorking: Bool
    let onCancel: () -> Void
    let onSave: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Grid(alignment: .trailing, horizontalSpacing: 18, verticalSpacing: 4) {
                GridRow {
                    Text("Needed by managed guests").gridColumnAlignment(.leading)
                    Text("Now (\(details.current.macOS) + \(details.current.linux))")
                    Text("Proposed (\(details.proposed.macOS) + \(details.proposed.linux))")
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                Divider()
                row("CPU cores", \.cpuCores) { "\($0)" }
                row("VM memory", \.memoryBytes, AllocationFormat.gib)
                row("VM storage", \.virtualMachineStorageBytes, AllocationFormat.gib)
                row("Startup drive", \.startupStorageBytes, AllocationFormat.gib)
            }
            .font(.callout)
            .monospacedDigit()
            Label(
                details.blocker ?? "The proposed mix fits this host now. Each pool's next start checks capacity again.",
                systemImage: details.canSave ? "checkmark.circle.fill" : "xmark.octagon.fill"
            )
            .foregroundStyle(details.canSave ? Color.green : Color.orange)
            .font(.callout)
            .fixedSize(horizontal: false, vertical: true)
            HStack {
                Text("Saving changes both counts together. Running jobs finish undisturbed.")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Cancel", action: onCancel).keyboardShortcut(.cancelAction)
                Button("Save for next start", action: onSave)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!details.canSave || isWorking)
            }
        }
    }

    private func row<Value>(_ title: String, _ keyPath: KeyPath<MixRequirements, Value>, _ format: @escaping (Value) -> String) -> some View {
        GridRow {
            Text(title)
            Text(details.currentFit.requirements.map { format($0[keyPath: keyPath]) } ?? "—")
            Text(details.proposedFit.requirements.map { format($0[keyPath: keyPath]) } ?? "—")
        }
    }
}
