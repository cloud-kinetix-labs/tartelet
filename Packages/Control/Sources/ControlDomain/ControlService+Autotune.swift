import ControlProtocol
import Foundation
import HistoryDomain
import SettingsDomain
import VirtualMachineDomain

/// The auto-tuning controller's pass, its timer, and how it reaches settings, diagnose, history and the audit log.
public extension ControlService {
    /// One auto-tuning pass, as `analytics autotune run` makes. Off, it only cancels a pending holdout.
    public func autotuneTick() async {
        _ = await autotune().pass(dryRun: false)
    }

    /// Runs the auto-tuning pass on a timer for as long as the app runs.
    public func startAutotune(every interval: Duration = .seconds(ControlCommands.autotuneTickSeconds)) {
        guard autotuneLoop == nil else {
            return
        }
        autotuneLoop = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: interval)
                await self?.autotuneTick()
            }
        }
    }
}

extension ControlService {
    func autotune() -> AutotuneCommands<Store> {
        let redactor = SecretRedactor(ssh: sshCredentialsStores, gitHub: gitHubCredentialsStore)
        let analytics = analyticsCommands()
        return AutotuneCommands(
            app: app, settings: settingsStore, store: autotuneStore, pools: pools, maximumCounts: maximumCounts,
            readCapacity: readCapacity,
            diagnose: { await analytics.diagnosisForThisMac(now: $0) },
            savedJobs: { [jobHistory] in await jobHistory.savedJobs() },
            importHistory: {
                let reply = await self.ops().importHistoryNow()
                return ControlJSON.isOK(reply) ? nil : ControlJSON.errorMessage(reply)
            },
            reviewAllocation: { await self.ops().allocationReview() },
            settingsSet: { pairs in
                guard let invocation = try? ControlCommands.parse(["settings", "set"] + pairs) else {
                    return ControlJSON.failure(.internalError, code: "internal", message: "The settings write could not be built.", app: self.app)
                }
                return self.settingsReply(invocation)
            },
            record: { decision in
                let entry = AuditEntry(
                    timestamp: decision.at,
                    command: "analytics autotune",
                    arguments: decision.targets.flatMap { [$0.key, $0.from, $0.to] },
                    caller: AuditCaller(pid: ProcessInfo.processInfo.processIdentifier, uid: getuid(), name: "autotune"),
                    outcome: decision.action.rawValue,
                    reason: decision.reason,
                    detail: decision.detail,
                    evidence: decision.evidence
                )
                let stored = self.auditLog.record(entry, redactor: redactor)
                self.eventLog.emit(type: "audit", data: stored.eventData, redactor: redactor)
            },
            now: now()
        )
    }
}
