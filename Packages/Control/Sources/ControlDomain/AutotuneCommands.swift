import ControlProtocol
import Foundation
import HistoryDomain
import SettingsDomain
import VirtualMachineDomain

/// `analytics autotune status|enable|disable|run`, and the pass the app runs on a timer. Safe by construction: it acts only
/// while enabled, only on a recommendation diagnose gave, only inside the `autotune.*` limits, and only through `settings set`.
@MainActor
struct AutotuneCommands<Store: SettingsStore> {
    let app: ControlAppInfo
    let settings: Store
    let store: AutotuneStore
    let pools: VirtualMachinePools
    let maximumCounts: [RunnerPool: Int]
    let readCapacity: @Sendable ([RunnerPool: String]) async throws -> HostCapacityReading
    let diagnose: (Date) async -> Diagnosis
    let savedJobs: () async -> (jobs: [JobRecord], problem: String?)
    /// `history import`, so a holdout is judged on jobs that ran during it. Nil when it finished, else why not.
    let importHistory: () async -> String?
    /// `allocation apply --dry-run`'s reply.
    let reviewAllocation: () async -> Data
    /// `settings set` with these KEY VALUE pairs; its reply.
    let settingsSet: ([String]) -> Data
    let record: (AutotuneDecision) -> Void
    let now: Date

    enum Outcome {
        case ran([AutotuneDecision])
        case disabled([AutotuneDecision])
        case busy
        case unreadable(String)
    }

    func handle(_ invocation: ControlInvocation) async -> Data {
        switch invocation.command.words {
        case ["analytics", "autotune", "status"]:
            return status()
        case ["analytics", "autotune", "enable"]:
            return await setEnabled(true)
        case ["analytics", "autotune", "disable"]:
            return await setEnabled(false)
        default:
            let dryRun = invocation.switches.contains("--dry-run")
            switch await pass(dryRun: dryRun) {
            case let .ran(decisions):
                return reply(RunProjection(dryRun: dryRun, enabled: settings.autotune.enabled, decisions: decisions))
            case .disabled:
                return failure(
                    .refused, "disabled", "Auto-tuning is off. `tartelet analytics autotune enable` turns it on; `--dry-run` shows what it would do."
                )
            case .busy:
                return failure(.refused, "busy", "Another auto-tuning run is still deciding. Nothing was changed.")
            case let .unreadable(message):
                return failure(.refused, "stateUnreadable", message + " Nothing was changed.")
            }
        }
    }

    /// One controller pass. Off, it only cancels a pending holdout. `dryRun` decides the same way and writes nothing.
    func pass(dryRun: Bool) async -> Outcome {
        if !dryRun {
            guard !store.isRunning else {
                return .busy
            }
            store.isRunning = true
        }
        defer {
            if !dryRun {
                store.isRunning = false
            }
        }
        var state: AutotuneState
        switch store.load() {
        case let .success(loaded):
            state = loaded
            store.auditedProblem = nil
        case let .failure(problem):
            if !dryRun, store.auditedProblem != problem.message {
                store.auditedProblem = problem.message
                record(AutotuneDecision(at: now, action: .skipped, reason: "stateUnreadable", detail: problem.message + " Nothing was changed."))
            }
            return .unreadable(problem.message)
        }
        let guardrails = settings.autotune
        var decisions: [AutotuneDecision] = []
        if !guardrails.enabled {
            if let pending = state.pending {
                decisions.append(cancellation(pending, dryRun: dryRun))
                state.pending = nil
            }
            if !dryRun {
                commit(decisions, to: &state)
                return .disabled(decisions)
            }
        }
        if let pending = state.pending {
            decisions += await judge(pending, guardrails: guardrails, state: &state, dryRun: dryRun)
        } else {
            decisions += await advise(guardrails: guardrails, state: &state, dryRun: dryRun)
        }
        if !dryRun {
            // `disable` may land while this pass waited on diagnose, capacity or an import; it wins.
            if switchedOff, let pending = state.pending {
                decisions.append(cancellation(pending))
                state.pending = nil
            }
            commit(decisions, to: &state)
        }
        return .ran(decisions)
    }

    /// Read again right before every write, so a pass never writes once auto-tuning is off.
    var switchedOff: Bool {
        !settings.autotune.enabled
    }

    func offDuringPass(_ targets: [AutotuneTarget], type: String? = nil) -> AutotuneDecision {
        AutotuneDecision(
            at: now, action: .skipped, reason: "disabled", detail: "Auto-tuning was turned off during this pass, so nothing was changed.",
            type: type, targets: targets
        )
    }

    /// Audits each decision, a repeated skip once, and saves the state. Whatever a write depends on was saved before the
    /// write, so a save that fails here loses only the last decision and the skip memory.
    private func commit(_ decisions: [AutotuneDecision], to state: inout AutotuneState) {
        guard !decisions.isEmpty else {
            return
        }
        for decision in decisions {
            if decision.action == .skipped {
                if state.lastSkips[decision.subject] == decision.reason {
                    continue
                }
                state.lastSkips[decision.subject] = decision.reason
            } else {
                state.lastSkips = [:]
            }
            record(decision)
        }
        state.lastDecision = decisions.last
        try? store.save(state)
    }

    private func setEnabled(_ enabled: Bool) async -> Data {
        let before = settings.autotune.enabled
        guard enabled else {
            return disable(wasEnabled: before)
        }
        if store.isRunning {
            return failure(.refused, "busy", "An auto-tuning pass is still deciding. Nothing was changed; try again.")
        }
        guard case var .success(state) = store.load() else {
            return failure(.refused, "stateUnreadable", "The auto-tuning state could not be read. Nothing was changed.")
        }
        let written = settingsSet(["autotune.enabled", "true"])
        guard ControlJSON.isOK(written) else {
            return written
        }
        if !state.blocked.isEmpty {
            state.blocked = [:]
            try? store.save(state)
        }
        return reply(EnableProjection(enabled: true, changed: !before))
    }

    /// The off-switch: it turns the controller off first, whatever state the controller's file is in.
    private func disable(wasEnabled before: Bool) -> Data {
        let written = settingsSet(["autotune.enabled", "false"])
        guard ControlJSON.isOK(written) else {
            return written
        }
        guard case var .success(state) = store.load(), let pending = state.pending else {
            return reply(DisableProjection(enabled: false, changed: before, cancelledHoldout: false))
        }
        if store.isRunning {
            // The running pass sees the switch before it writes and cancels the holdout when it saves.
            return reply(DisableProjection(enabled: false, changed: before, cancelledHoldout: true))
        }
        state.pending = nil
        commit([cancellation(pending)], to: &state)
        return reply(DisableProjection(enabled: false, changed: before, cancelledHoldout: true))
    }

    private func cancellation(_ pending: AutotunePending, dryRun: Bool = false) -> AutotuneDecision {
        AutotuneDecision(
            at: now, action: .cancelled, reason: "disabled",
            detail: dryRun
                ? "Auto-tuning is off, so a run would cancel the holdout; the change would keep its values. \(Self.dryRunNote)"
                : "Auto-tuning was turned off during the holdout. The change keeps its values and is no longer judged.",
            targets: pending.targets
        )
    }

    static var dryRunNote: String { "Dry run: nothing was changed." }

    /// What `settings set` would refuse, asked through its own dry run, so a dry pass reports the refusal a real write meets.
    func writeRefusal(_ pairs: [String]) -> String? {
        let checked = settingsSet(pairs + ["--dry-run"])
        return ControlJSON.isOK(checked) ? nil : ControlJSON.errorMessage(checked)
    }

    func reply(_ result: some Encodable) -> Data {
        ControlJSON.line(ControlReply(app: app, result: result))
    }

    func failure(_ exit: ControlExit, _ code: String, _ message: String) -> Data {
        ControlJSON.failure(exit, code: code, message: message, app: app)
    }
}

extension ControlJSON {
    static func isOK(_ reply: Data) -> Bool {
        (try? JSONSerialization.jsonObject(with: reply) as? [String: Any])?["ok"] as? Bool == true
    }

    static func errorMessage(_ reply: Data) -> String {
        let object = try? JSONSerialization.jsonObject(with: reply) as? [String: Any]
        return (object?["error"] as? [String: Any])?["message"] as? String ?? "The write was refused."
    }
}

struct RunProjection: Encodable {
    var dryRun: Bool
    var enabled: Bool
    var decisions: [AutotuneDecision]
}

struct EnableProjection: Encodable {
    var enabled: Bool
    var changed: Bool
}

struct DisableProjection: Encodable {
    var enabled: Bool
    var changed: Bool
    var cancelledHoldout: Bool
}
