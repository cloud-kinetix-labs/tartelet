import ControlProtocol
import Foundation
import GitHubDomain
import HistoryDomain
import SettingsDomain
import VirtualMachineDomain

/// Runs each command through the objects the Settings window and the menu bar use, and answers in JSON.
/// Reads, except `vm start` and `vm stop`, which do what the Settings window's Start and Shut Down do, `vm exec`, which
/// runs a command inside a manual VM or slots role VM, `vm copy-file`, which copies a file or folder into or out of one,
/// `pool start` (the menu bar's Start), `pool drain` (the menu bar's Stop), `pool stop`
/// (an immediate stop that deletes clones), `vm add`, `vm copy`, `vm remove`, `vm protect`, `vm launcher` and `vm prune`, which
/// change the same manual VM list the Settings window edits or delete leftover runner clones, `settings set`, which saves the Settings window's store,
/// `auth set` and `auth clear`, which write the same Keychain stores the Settings window uses, the slots writes,
/// which change only the Slots folder, `history import`, which reads GitHub into the local ledger,
/// `allocation apply`, which saves the reviewed pool counts, `analytics fleet`, which imports local-network snapshots
/// into the fleet store, and `hooks set|remove|test`, which save or run host hooks.
/// `vm ip` and `vm wait` read a guest's address and readiness and never start a VM.
/// `ssh-config` maps each manual and role VM name to its current address and guest username, and never writes a password.
/// `--print` reads the machines already on the list and writes nothing. After Tartelet's SSH file exists, later owner
/// commands rewrite that file from the listed machines without discovering guests. A read-only caller never rewrites it.
/// `vm list`, `vm exec`, `vm copy-file`, `vm ip`, `vm wait`, the VM writes and every slots command run the same discovery the Settings window runs, which can
/// add running guests from other libraries to the saved list. `images list`, `events`, `logs export`, `hooks list` and
/// `allocation check`, `layout check`, `layout plan`, `layout size`, `analytics job`, `analytics host`, `analytics steps`, `analytics tests`, `analytics cache`,
/// `analytics selective`, `analytics snapshot`, `audit` and `tasks` read and save nothing.
/// `analytics report` stores one hook report in the analytics store.
/// Every write, including a refused one, is recorded in the audit log.
@MainActor
public final class ControlService<Store: SettingsStore> {
    let app: ControlAppInfo
    let settingsStore: Store
    let pools: VirtualMachinePools
    private let manualMachines: ManualMachines
    let jobHistory: JobHistory
    private let telemetry: ResourceTelemetry
    private let hookTelemetry: HookTelemetry
    private let hookInbox: () -> URL
    private let fleet: FleetRepository
    private let fleetSource: FleetSnapshotSource
    private let hostID: String
    let readCapacity: @Sendable ([RunnerPool: String]) async throws -> HostCapacityReading
    let sshCredentialsStores: [RunnerPool: VirtualMachineSSHCredentialsStore]
    let gitHubCredentialsStore: GitHubCredentialsStore
    private let sshProbe: GuestSSHProbe
    private let sshConfig: SSHConfigFiles?
    private let slots: SlotController?
    private let keepAwake: KeepAwakeController?
    private let loginRestore: LoginRestoreController<Store>?
    private let applyLaunchAtLogin: (@MainActor (Bool) throws -> Void)?
    private let answeringProcess: AnsweringProcess
    private let requestShutdown: (@MainActor () -> Void)?
    private let isEditorStarted: @MainActor () -> Bool
    private let beforeSettingsWrite: (@MainActor (Int) throws -> Void)?
    public let eventLog: EventLog
    public let auditLog: AuditLog
    private let logsDirectory: URL
    let operations: OperationLog
    private let hooks: HookCommands
    let autotuneStore: AutotuneStore
    let now: @MainActor () -> Date
    var autotuneLoop: Task<Void, Never>?
    private var slotsWatch: Task<Void, Never>?
    private var slotsSignal: SlotsSignal?
    private var slotsWatchPrimed = false

    public init(
        app: ControlAppInfo,
        settingsStore: Store,
        pools: VirtualMachinePools,
        manualMachines: ManualMachines,
        jobHistory: JobHistory,
        telemetry: ResourceTelemetry,
        hookTelemetry: HookTelemetry,
        hookInbox: @escaping () -> URL,
        fleet: FleetRepository? = nil,
        fleetSource: FleetSnapshotSource = LocalOnlyFleetSource(),
        hostID: String = UUID().uuidString,
        readCapacity: @escaping @Sendable ([RunnerPool: String]) async throws -> HostCapacityReading,
        sshCredentialsStores: [RunnerPool: VirtualMachineSSHCredentialsStore],
        gitHubCredentialsStore: GitHubCredentialsStore,
        sshProbe: GuestSSHProbe,
        sshConfig: SSHConfigFiles? = nil,
        slots: SlotController? = nil,
        keepAwake: KeepAwakeController? = nil,
        loginRestore: LoginRestoreController<Store>? = nil,
        applyLaunchAtLogin: (@MainActor (Bool) throws -> Void)? = nil,
        answeringProcess: AnsweringProcess = .menuBar,
        requestShutdown: (@MainActor () -> Void)? = nil,
        isEditorStarted: @escaping @MainActor () -> Bool = { false },
        beforeSettingsWrite: (@MainActor (Int) throws -> Void)? = nil,
        eventLog: EventLog? = nil,
        auditLog: AuditLog? = nil,
        logsDirectory: URL? = nil,
        hooksDirectory: URL? = nil,
        autotuneDirectory: URL? = nil,
        hookTimeLimit: TimeInterval = TimeInterval(ControlCommands.hookTimeLimitSeconds),
        now: @escaping @MainActor () -> Date = Date.init
    ) {
        self.app = app
        self.settingsStore = settingsStore
        self.pools = pools
        self.manualMachines = manualMachines
        self.jobHistory = jobHistory
        self.telemetry = telemetry
        self.hookTelemetry = hookTelemetry
        self.hookInbox = hookInbox
        self.fleet = fleet ?? FleetRepository(store: MemoryFleetStore())
        self.fleetSource = fleetSource
        self.hostID = hostID
        self.readCapacity = readCapacity
        self.sshCredentialsStores = sshCredentialsStores
        self.gitHubCredentialsStore = gitHubCredentialsStore
        self.sshProbe = sshProbe
        self.sshConfig = sshConfig
        self.slots = slots
        self.keepAwake = keepAwake
        self.loginRestore = loginRestore
        self.applyLaunchAtLogin = applyLaunchAtLogin
        self.answeringProcess = answeringProcess
        self.requestShutdown = requestShutdown
        self.isEditorStarted = isEditorStarted
        self.beforeSettingsWrite = beforeSettingsWrite
        self.eventLog = eventLog ?? EventLog(directory: nil)
        self.auditLog = auditLog ?? AuditLog(directory: nil)
        self.logsDirectory = logsDirectory ?? FileManager.default.temporaryDirectory.appending(path: "tartelet-logs")
        operations = OperationLog(finishedRetention: ControlCommands.finishedTaskRetention)
        autotuneStore = AutotuneStore(directory: autotuneDirectory)
        self.now = now
        let store = HookStore(directory: hooksDirectory)
        let ssh = sshCredentialsStores
        let gitHub = gitHubCredentialsStore
        let events = self.eventLog
        self.hooks = HookCommands(
            app: app, store: store, timeLimit: hookTimeLimit,
            redactor: { SecretRedactor(ssh: ssh, gitHub: gitHub) },
            emit: { _, _ in },
            latestEvent: { type in events.retained().last { $0.type == type } }
        )
        hooks.emit = { [weak self] type, data in
            self?.emit(type, data: data)
        }
        if slots != nil {
            slotsWatch = Task { @MainActor [weak self] in
                await self?.watchSlots()
            }
        }
    }

    deinit {
        slotsWatch?.cancel()
        autotuneLoop?.cancel()
    }

    public func handle(_ request: ControlRequest) async -> Data {
        let matched = ControlCommands.match(request.argv)?.command
        if request.readOnly, let matched, matched.writes {
            let generation = planGeneration(for: matched)
            let reply = ControlJSON.failure(
                .forbidden, code: "readOnly",
                message: "The caller is granted read-only access and asked for a write. Nothing was changed.",
                app: app
            )
            await recordWrite(
                request: request, command: matched, invocation: nil, reply: reply, generationBefore: generation
            )
            return reply
        }
        let generationBefore = planGeneration(for: matched)
        let invocation: ControlInvocation?
        let reply: Data
        do {
            let parsed = try ControlCommands.parse(request.argv)
            invocation = parsed
            await keepAwake?.refresh()
            reply = await answer(parsed, request: request)
            await keepAwake?.refresh()
        } catch let error as ControlUsageError {
            invocation = nil
            reply = ControlJSON.failure(.usage, code: "usage", message: error.message, app: app)
        } catch {
            invocation = nil
            reply = ControlJSON.failure(.internalError, code: "internal", message: error.localizedDescription, app: app)
        }
        if let matched, matched.writes {
            await recordWrite(
                request: request, command: matched, invocation: invocation, reply: reply, generationBefore: generationBefore
            )
        }
        if let invocation, invocation.command.words != ["ssh-config"], !request.readOnly, let sshConfig {
            await SSHConfigCommands(
                manualMachines: manualMachines, sshCredentialsStores: sshCredentialsStores, files: sshConfig, app: app
            ).refreshIfWritten()
        }
        return reply
    }

    private func answer(_ invocation: ControlInvocation, request: ControlRequest) async -> Data {
        let command = invocation.command
        switch command.words {
        case ["status"]:
            return reply(status())
        case ["events"]:
            return ControlJSON.failure(.usage, code: "usage", message: "events is a stream; the control server writes NDJSON.", app: app)
        case let words where words.first == "pool":
            let reply = await PoolCommands(
                app: app, settingsStore: settingsStore, pools: pools, readCapacity: readCapacity,
                sshCredentialsStores: sshCredentialsStores, gitHubCredentialsStore: gitHubCredentialsStore,
                maximumCounts: maximumCounts
            ).handle(invocation)
            emitPool(invocation, reply: reply)
            recordPoolIntent(invocation, reply: reply)
            return trackPool(reply)
        case ["capacity"]:
            return await capacity(invocation.counts)
        case ["images", "list"]:
            return await imagesList()
        case ["layout", "check"], ["layout", "plan"]:
            return await layoutReply(invocation)
        case ["layout", "size"]:
            return await sizeReply(invocation)
        case ["vm", "list"]:
            await manualMachines.refresh()
            return reply(ManualMachinesProjection(manualMachines))
        case ["vm", "start"]:
            emit("vmStarting", data: ["name": invocation.arguments[0]])
            return await change(invocation.arguments[0], starting: true)
        case ["vm", "stop"]:
            emit("vmStopping", data: ["name": invocation.arguments[0]])
            return await change(invocation.arguments[0], starting: false)
        case ["vm", "exec"]:
            return await exec(invocation, input: request.standardInput)
        case ["vm", "copy-file"]:
            return await copyFile(invocation)
        case ["vm", "ip"]:
            return await guestCommands().ip(invocation)
        case ["vm", "wait"]:
            return await guestCommands().wait(invocation)
        case ["ssh-config"]:
            return await sshConfigReply(invocation)
        case ["vm", "add"], ["vm", "copy"], ["vm", "remove"], ["vm", "protect"], ["vm", "launcher"], ["vm", "prune"]:
            return await VMCommands(
                manualMachines: manualMachines, settingsStore: settingsStore, pools: pools, slots: slots, app: app,
                takenNames: { await self.layoutTakenNames() }
            ).handle(invocation)
        case ["history"]:
            jobHistory.refreshReport()
            return reply(HistoryProjection(jobHistory))
        case ["history", "import"], ["logs", "export"], ["allocation", "check"], ["allocation", "apply"]:
            return await ops().handle(invocation)
        case ["audit"]:
            return AuditCommands(auditLog: auditLog, app: app).handle(invocation)
        case ["tasks"], ["tasks", "status"]:
            return tasks(invocation)
        case ["hooks", "list"], ["hooks", "set"], ["hooks", "remove"], ["hooks", "test"]:
            return await hooks.handle(invocation, readOnly: request.readOnly)
        case ["analytics", "job"], ["analytics", "host"], ["analytics", "steps"], ["analytics", "tests"],
             ["analytics", "cache"], ["analytics", "selective"],
             ["analytics", "snapshot"], ["analytics", "fleet"]:
            return await analyticsCommands().handle(invocation)
        case ["analytics", "diagnose"]:
            return await analyticsCommands().diagnose(invocation, now: now())
        case let words where words.starts(with: ["analytics", "autotune"]):
            return await autotune().handle(invocation)
        case ["analytics", "report"]:
            return await analyticsCommands().handle(invocation, input: request.standardInput)
        case ["settings", "get"], ["settings", "set"]:
            return settingsReply(invocation)
        case ["auth", "status"], ["auth", "set"], ["auth", "clear"]:
            return AuthCommands(
                store: settingsStore, gitHub: gitHubCredentialsStore, ssh: sshCredentialsStores, pools: pools,
                isEditorStarted: isEditorStarted, app: app
            ).handle(invocation, input: request.standardInput)
        case ["daemon", "stop"]:
            loginRestore?.freeze()
            return await DaemonCommands(
                app: app, answeringProcess: answeringProcess, pools: pools, requestShutdown: requestShutdown
            ).stop()
        case ["daemon", "start"]:
            return ControlJSON.failure(
                .usage, code: "usage",
                message: "daemon start is answered by the command itself, not by the running process.",
                app: app
            )
        case ["version"]:
            return reply(Empty())
        case let words where words.first == "slots":
            guard let slots else {
                return ControlJSON.failure(.usage, code: "usage", message: "This app does not keep slots", app: app)
            }
            let reply = await SlotsCommands(controller: slots, app: app, takenNames: { await self.layoutTakenNames() })
                .handle(invocation)
            await emitSlots(invocation, reply: reply, controller: slots)
            return trackSlots(invocation, reply: reply)
        default:
            return ControlJSON.failure(.usage, code: "usage", message: "\(command.name) is not answered by this app", app: app)
        }
    }

    private func guestCommands() -> GuestCommands {
        GuestCommands(
            manualMachines: manualMachines, sshCredentialsStores: sshCredentialsStores, sshProbe: sshProbe, app: app
        )
    }

    private func sshConfigReply(_ invocation: ControlInvocation) async -> Data {
        guard let sshConfig else {
            return ControlJSON.failure(.usage, code: "usage", message: "This app does not keep ssh-config", app: app)
        }
        return await SSHConfigCommands(
            manualMachines: manualMachines, sshCredentialsStores: sshCredentialsStores, files: sshConfig, app: app
        ).handle(invocation)
    }

    /// The fleets' own limits, which the Settings window also offers as each count's maximum.
    var maximumCounts: [RunnerPool: Int] {
        Dictionary(uniqueKeysWithValues: RunnerPool.allCases.map { ($0, pools.fleet($0).maximumNumberOfMachines) })
    }

    public func stream(_ request: ControlRequest, write: (Data) -> Bool) async -> Data? {
        let invocation: ControlInvocation
        do {
            invocation = try ControlCommands.parse(request.argv)
        } catch let error as ControlUsageError {
            return ControlJSON.failure(.usage, code: "usage", message: error.message, app: app)
        } catch {
            return ControlJSON.failure(.internalError, code: "internal", message: error.localizedDescription, app: app)
        }
        guard invocation.command.words == ["events"] else {
            return await handle(request)
        }
        return await ops().streamEvents(invocation, write: write)
    }

    public func ingestHookInbox() async {
        await analyticsCommands().ingestPending()
    }

    public func recordLifecycle(_ event: VirtualMachineLifecycleEvent, pool: RunnerPool) {
        switch event.kind {
        case .fleetStarted:
            emit("poolStarted", data: ["pool": pool.rawValue, "count": event.detail ?? ""])
        case .fleetStopped:
            emit("poolStopped", data: ["pool": pool.rawValue])
        case .started:
            emit("runnerStarting", data: ["pool": pool.rawValue, "slot": event.slot ?? "", "template": event.template])
        case .exited:
            emit("runnerStopping", data: ["pool": pool.rawValue, "slot": event.slot ?? "", "template": event.template])
            if event.detail != "stopped early" {
                emit("runnerFinished", data: ["pool": pool.rawValue, "slot": event.slot ?? "", "template": event.template])
            }
        case .deleted:
            emit("runnerStopping", data: ["pool": pool.rawValue, "slot": event.slot ?? "", "template": event.template])
        default:
            break
        }
    }

    public func emit(_ type: String, data: [String: String] = [:]) {
        let event = eventLog.emit(type: type, data: data, redactor: SecretRedactor(ssh: sshCredentialsStores, gitHub: gitHubCredentialsStore))
        hooks.consider(event)
    }

    public func noteSlots() async {
        await observeSlots(emitChanges: slotsWatchPrimed)
        slotsWatchPrimed = true
    }
}

private extension ControlService {
    func reply(_ result: some Encodable) -> Data {
        ControlJSON.line(ControlReply(app: app, result: result))
    }

    func planGeneration(for command: ControlCommand?) -> Int? {
        guard command?.writes == true, command?.words.first == "slots", let slots else {
            return nil
        }
        return (try? slots.currentPlan())?.generation ?? 0
    }

    func recordWrite(
        request: ControlRequest, command: ControlCommand, invocation: ControlInvocation?, reply: Data, generationBefore: Int?
    ) async {
        let object = (try? JSONSerialization.jsonObject(with: reply) as? [String: Any]) ?? [:]
        let ok = object["ok"] as? Bool == true
        let errorCode = ok ? nil : (object["error"] as? [String: Any])?["code"] as? String
        let generationAfter = command.words.first == "slots" ? planGeneration(for: command) : nil
        let redactor = SecretRedactor(ssh: sshCredentialsStores, gitHub: gitHubCredentialsStore)
        let entry = AuditEntry(
            timestamp: Date(),
            command: command.name,
            arguments: AuditArguments.recorded(argv: request.argv, command: command, invocation: invocation, redactor: redactor),
            caller: AuditCaller(request.caller),
            outcome: ok ? "ok" : "refused",
            errorCode: errorCode,
            generationBefore: generationBefore,
            generationAfter: generationAfter
        )
        let stored = auditLog.record(entry, redactor: redactor)
        eventLog.emit(type: "audit", data: stored.eventData, redactor: redactor)
    }

    func tasks(_ invocation: ControlInvocation) -> Data {
        do {
            try refreshOperations()
        } catch let error as SlotError {
            return ControlJSON.failure(.internalError, code: error.code.rawValue, message: error.message, app: app)
        } catch {
            return ControlJSON.failure(.internalError, code: "internal", message: error.localizedDescription, app: app)
        }
        return TasksCommands(app: app, operations: operations).handle(invocation)
    }

    /// Marks slots and pool operations finished from the files and fleet flags, without refreshing VMs.
    func refreshOperations() throws {
        if let slots {
            let revisions = try slots.planRevisions()
            for operation in operations.listed(all: false) where operation.kind == "slots" {
                guard let generation = operation.slotsGeneration else {
                    continue
                }
                if let current = revisions.generation, current > generation {
                    operations.finish(operation.id, outcome: OperationLog.replaced)
                } else if revisions.settledGeneration >= generation {
                    operations.finish(operation.id, outcome: OperationLog.succeeded)
                }
            }
        }
        for operation in operations.listed(all: false) {
            guard let action = operation.poolAction else {
                continue
            }
            if poolReached(action) {
                operations.finish(operation.id, outcome: OperationLog.succeeded)
            }
        }
        if let id = operations.historyImportID, operations.historyImportSummary != nil {
            let failed = operations.historyImportSummary.map { summary in
                switch summary.outcome {
                case .complete, .partial:
                    false
                case .permissionNotGranted, .failed:
                    true
                }
            } ?? false
            operations.finish(id, outcome: failed ? OperationLog.failed : OperationLog.succeeded)
        }
    }

    func poolReached(_ action: String) -> Bool {
        let draining = RunnerPool.allCases.contains { pools.fleet($0).isStopping }
        if action == "start" {
            return pools.isAnyStarted && !draining
        }
        return !pools.isAnyStarted && !draining
    }

    func trackSlots(_ invocation: ControlInvocation, reply: Data) -> Data {
        let planWrites: Set<[String]> = [
            ["slots", "set"], ["slots", "switch"], ["slots", "drain"], ["slots", "use"], ["slots", "cancel"]
        ]
        guard planWrites.contains(invocation.command.words), !invocation.switches.contains("--dry-run"),
              let object = try? JSONSerialization.jsonObject(with: reply) as? [String: Any], object["ok"] as? Bool == true,
              let result = object["result"] as? [String: Any],
              let generation = (result["plan"] as? [String: Any])?["generation"] as? Int else {
            return reply
        }
        try? refreshOperations()
        for operation in operations.listed(all: false) where operation.kind == "slots" && operation.slotsGeneration != generation {
            operations.finish(operation.id, outcome: OperationLog.replaced)
        }
        let operation = operations.running(kind: "slots") ?? operations.start(kind: "slots", slotsGeneration: generation)
        if result["state"] as? String == "settled" {
            operations.finish(operation.id, outcome: OperationLog.succeeded)
        }
        return attachingID(reply, id: operation.id)
    }

    func trackPool(_ reply: Data) -> Data {
        guard let object = try? JSONSerialization.jsonObject(with: reply) as? [String: Any], object["ok"] as? Bool == true,
              let result = object["result"] as? [String: Any], let action = result["action"] as? String else {
            return reply
        }
        try? refreshOperations()
        if poolReached(action) {
            if let running = operations.running(kind: "pool \(action)") {
                operations.finish(running.id, outcome: OperationLog.succeeded)
                return attachingID(reply, id: running.id)
            }
            return reply
        }
        let kind = "pool \(action)"
        let operation = operations.running(kind: kind) ?? operations.start(kind: kind, poolAction: action)
        return attachingID(reply, id: operation.id)
    }

    func attachingID(_ reply: Data, id: String) -> Data {
        guard var object = try? JSONSerialization.jsonObject(with: reply) as? [String: Any],
              var result = object["result"] as? [String: Any] else {
            return reply
        }
        result["id"] = id
        object["result"] = result
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) else {
            return reply
        }
        return data + Data("\n".utf8)
    }

    func recordPoolIntent(_ invocation: ControlInvocation, reply: Data) {
        guard let object = try? JSONSerialization.jsonObject(with: reply) as? [String: Any], object["ok"] as? Bool == true else {
            return
        }
        switch invocation.command.words {
        case ["pool", "start"]:
            loginRestore?.recordStarted(RunnerPool.allCases.filter { pools.fleet($0).isStarted })
        case ["pool", "stop"], ["pool", "drain"]:
            loginRestore?.recordStopped()
        default:
            break
        }
    }

    func emitPool(_ invocation: ControlInvocation, reply: Data) {
        guard let object = try? JSONSerialization.jsonObject(with: reply) as? [String: Any], object["ok"] as? Bool == true else {
            return
        }
        switch invocation.command.words {
        case ["pool", "drain"]:
            emit("poolDraining", data: ["state": "draining"])
        default:
            break
        }
    }

    func emitSlots(_ invocation: ControlInvocation, reply: Data, controller: SlotController) async {
        guard invocation.command.writes, !invocation.switches.contains("--dry-run"),
              let object = try? JSONSerialization.jsonObject(with: reply) as? [String: Any], object["ok"] as? Bool == true else {
            return
        }
        let generation = ((object["result"] as? [String: Any])?["plan"] as? [String: Any])?["generation"] as? Int
        if let generation {
            emit("slotsGenerationSaved", data: ["generation": String(generation)])
        }
        await observeSlots(emitChanges: true)
        slotsWatchPrimed = true
    }

    func watchSlots() async {
        await noteSlots()
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(1))
            await noteSlots()
        }
    }

    func observeSlots(emitChanges: Bool) async {
        // Reading the host costs a `ps` and a probe of every guest, so it waits until there is a plan whose state can
        // still change. A plan that settled stays settled until a newer generation is written, and a write comes through here.
        guard let slots, let plan = try? slots.currentPlan() else {
            return
        }
        if emitChanges, slotsSignal == SlotsSignal(generation: plan.generation, state: "settled") {
            return
        }
        guard let observation = try? await slots.peek(), let generation = observation.plan?.generation else {
            return
        }
        let state: String
        if observation.isCarriedOut || observation.assessment?.state == .settled {
            state = "settled"
        } else if observation.assessment?.state == .blocked {
            state = "blocked"
        } else {
            state = "pending"
        }
        let signal = SlotsSignal(generation: generation, state: state)
        defer { slotsSignal = signal }
        guard emitChanges, signal != slotsSignal else {
            return
        }
        if state == "settled" {
            emit("slotsGenerationSettled", data: ["generation": String(generation)])
        } else if state == "blocked" {
            emit("slotsGenerationBlocked", data: ["generation": String(generation)])
        }
    }

    func status() -> StatusProjection {
        StatusProjection(
            tartHome: settingsStore.tartHomeFolderURL?.path(percentEncoded: false),
            selectedLibrary: ManualMachineID(library: manualMachines.selectedLibrary(), name: "").library,
            startPoolsAtLaunch: settingsStore.startVirtualMachinesOnLaunch,
            launchAtLogin: settingsStore.launchAtLogin,
            highestStartPressure: settingsStore.highestStartPressure.rawValue,
            cpuOvercommit: settingsStore.cpuOvercommit,
            keepAwakeHold: keepAwake?.isHolding ?? false,
            answeringProcess: answeringProcess.rawValue,
            restoredPools: loginRestore?.restoredPools ?? false,
            restoredPlan: loginRestore?.restoredPlan ?? false,
            restoreBlocked: (loginRestore?.restoreBlocked ?? []).map {
                RestoreBlockProjection(target: $0.target, reasons: $0.reasons)
            },
            pools: Dictionary(uniqueKeysWithValues: RunnerPool.allCases.map { pool in
                let fleet = pools.fleet(pool)
                let sshCredentials = sshCredentialsStores[pool]
                let configuration = sshCredentials.map { credentials in
                    ConfigurationState(
                        pool: pool, settingsStore: settingsStore,
                        virtualMachineSSHCredentialsStore: credentials, githubCredentialsStore: gitHubCredentialsStore
                    )
                }
                return (pool.rawValue, StatusProjection.Pool(
                    template: settingsStore[pool: pool, \.virtualMachine].templateName,
                    count: settingsStore[pool: pool, \.numberOfVirtualMachines],
                    maximum: fleet.maximumNumberOfMachines,
                    started: fleet.isStarted,
                    stopping: fleet.isStopping,
                    heldStarts: fleet.heldStarts.mapValues { $0.map(\.description) },
                    startRefusal: pools.startRefusals[pool],
                    configuration: configuration.map(\.code) ?? "unknown",
                    instruction: configuration?.shortInstruction,
                    sshLogin: sshCredentials.map { Secret(isSet: !($0.username ?? "").isEmpty && !($0.password ?? "").isEmpty) } ?? .unset,
                    runner: StatusProjection.Runner(
                        name: settingsStore[pool: pool, \.runnerName],
                        labels: settingsStore[pool: pool, \.runnerLabels],
                        group: settingsStore[pool: pool, \.runnerGroup],
                        disableDefaultLabels: settingsStore[pool: pool, \.runnerDisableDefaultLabels],
                        disableUpdates: settingsStore[pool: pool, \.runnerDisableUpdates]
                    )
                ))
            }),
            places: statusPlaces(),
            gitHub: StatusProjection.GitHub(
                scope: settingsStore.githubRunnerScope.rawValue,
                organization: gitHubCredentialsStore.organizationName,
                owner: gitHubCredentialsStore.ownerName,
                repository: gitHubCredentialsStore.repositoryName,
                appID: Secret(isSet: !(gitHubCredentialsStore.appId ?? "").isEmpty),
                privateKey: Secret(isSet: gitHubCredentialsStore.privateKey != nil)
            )
        )
    }

    /// The host, then each pool's template as a VM: where a pool's jobs run.
    private func statusPlaces() -> [VMLayout.Listed] {
        var places = [VMLayout.Listed.host(HostIdentity.current())]
        for pool in RunnerPool.allCases {
            guard let template = settingsStore[pool: pool, \.virtualMachine].templateName else {
                continue
            }
            places.append(VMLayout.Listed(
                where: "vm", name: template, system: pool == .macOS ? "darwin" : "linux",
                state: pools.fleet(pool).isStarted ? "running" : "stopped", detail: "template of the \(pool.rawValue) pool"
            ))
        }
        return places
    }

    /// `vm start` and `vm stop`: the same calls as the Settings window's buttons, so the same checks, the same
    /// capacity gate and the same refusals apply.
    /// The request's task is cancelled when the command that sent it went away, which a timeout does too. Nothing is
    /// changed after that: the check runs before the refresh, after it, and again before the capacity check and the
    /// launch. Once the guest is launched or its command is running the change finishes on its own task, so a command
    /// that left cannot cut it short.
    func change(_ name: String, starting: Bool) async -> Data {
        guard !Task.isCancelled else {
            return commandWentAway()
        }
        await manualMachines.refresh()
        guard !Task.isCancelled else {
            return commandWentAway()
        }
        let matches = manualMachines.machines.filter { $0.id.name == name }
        guard let machine = matches.first, matches.count == 1 else {
            let message = matches.isEmpty
                ? "No manual VM is named \(name). `tartelet vm list` shows them."
                : "More than one manual VM is named \(name), so none was changed."
            let code = matches.isEmpty ? "notFound" : "ambiguous"
            return ControlJSON.failure(.usage, code: code, message: message, app: app)
        }
        let commandLeft = CommandLeft()
        return await withTaskCancellationHandler {
            await Task { await perform(machine, name: name, starting: starting, abandoned: commandLeft.hasLeft) }.value
        } onCancel: {
            commandLeft.leave()
        }
    }

    func perform(_ machine: ManualMachine, name: String, starting: Bool, abandoned: () -> Bool) async -> Data {
        do {
            if starting {
                try await manualMachines.start(machine.id, abandoned: abandoned)
            } else if abandoned() {
                throw CancellationError()
            } else if try await manualMachines.requestShutdown(machine.id) == .stillRunning {
                return ControlJSON.failure(
                    .refused, code: "stillRunning",
                    message: "\(name) is still running: the stop request was delivered but it has not stopped in time. "
                        + "Nothing was forced.",
                    app: app
                )
            }
        } catch is CancellationError {
            return commandWentAway()
        } catch let refusal as CapacityRefusal {
            return ControlJSON.failure(
                .refused, code: "capacity", message: refusal.localizedDescription,
                reasons: refusal.reasons.map(\.description), app: app
            )
        } catch ManualMachineError.commandTimedOut(let message) {
            return ControlJSON.failure(.timedOut, code: "timedOut", message: message, app: app)
        } catch ManualMachineError.inProgress(let message) {
            return ControlJSON.failure(.refused, code: "inProgress", message: "\(name): \(message)", app: app)
        } catch {
            return ControlJSON.failure(.refused, code: "refused", message: error.localizedDescription, app: app)
        }
        let state = manualMachines.machine(machine.id).map { ManualMachinesProjection.state($0.state) }
        let action = starting ? "start" : "stop"
        return reply(MachineChangeProjection(name: name, action: action, state: state?.0 ?? "unknown"))
    }

    /// `vm exec`: the VM by the name `vm start` takes, then its command through Tart's guest agent. A command that ran
    /// answers with envelope exit 0 and the guest's own exit code in the result; only a command that did not run is an error.
    /// A stopped VM is never started, and an ephemeral runner guest is refused.
    func exec(_ invocation: ControlInvocation, input: Data) async -> Data {
        let name = invocation.arguments[0]
        let command = GuestCommand(
            arguments: invocation.rest, user: invocation.strings["--user"]?.first,
            timeout: .seconds(Int64(invocation.counts["--timeout"] ?? ControlCommands.defaultExecTimeout)), standardInput: input
        )
        guard !Task.isCancelled else {
            return commandWentAway()
        }
        await manualMachines.refresh()
        guard !Task.isCancelled else {
            return commandWentAway()
        }
        if !manualMachines.machines.contains(where: { $0.id.name == name }), let pool = ephemeralRunnerPool(named: name) {
            return ControlJSON.failure(
                .refused, code: "poolGuest",
                message: "\(name) is an ephemeral runner guest of the \(pool.rawValue) pool. "
                    + "vm exec runs only in manual VMs and slots role VMs. No command was run.",
                app: app
            )
        }
        do {
            let result = try await manualMachines.exec(name, command)
            return ControlJSON.line(ControlReply(app: app, result: GuestCommandProjection(vm: name, result)))
        } catch let error as GuestCommandError {
            return ControlJSON.failure(
                ControlCommands.ExecErrors.exit(for: error.code.rawValue), code: error.code.rawValue, message: error.message, app: app
            )
        } catch is CancellationError {
            return commandWentAway()
        } catch {
            return ControlJSON.failure(.internalError, code: "internal", message: error.localizedDescription, app: app)
        }
    }

    /// `vm copy-file`: the VM by the name `vm exec` takes, then the copy. A stopped VM is never started, and an
    /// ephemeral runner guest is refused. An existing destination is refused unless `--overwrite` is given.
    func copyFile(_ invocation: ControlInvocation) async -> Data {
        let name = invocation.arguments[0]
        let path = invocation.arguments[1]
        let overwrite = invocation.switches.contains("--overwrite")
        let request: GuestCopyRequest
        if let host = invocation.strings["--to-guest"]?.first {
            request = GuestCopyRequest(direction: .toGuest, hostPath: host, guestPath: path, overwrite: overwrite)
        } else if let guest = invocation.strings["--from-guest"]?.first {
            request = GuestCopyRequest(direction: .fromGuest, hostPath: path, guestPath: guest, overwrite: overwrite)
        } else {
            return ControlJSON.failure(
                .usage, code: "usage",
                message: "vm copy-file needs exactly one of --to-guest or --from-guest.",
                app: app
            )
        }
        guard !Task.isCancelled else {
            return commandWentAway()
        }
        await manualMachines.refresh()
        guard !Task.isCancelled else {
            return commandWentAway()
        }
        if !manualMachines.machines.contains(where: { $0.id.name == name }), let pool = ephemeralRunnerPool(named: name) {
            return ControlJSON.failure(
                .refused, code: "poolGuest",
                message: "\(name) is an ephemeral runner guest of the \(pool.rawValue) pool. "
                    + "vm copy-file works only on manual VMs and slots role VMs. Nothing was copied.",
                app: app
            )
        }
        do {
            let result = try await manualMachines.copyFile(name, request)
            return ControlJSON.line(ControlReply(app: app, result: GuestCopyProjection(vm: name, result)))
        } catch let error as GuestCopyError {
            return ControlJSON.failure(
                ControlCommands.CopyErrors.exit(for: error.code.rawValue), code: error.code.rawValue, message: error.message, app: app
            )
        } catch is CancellationError {
            return commandWentAway()
        } catch {
            return ControlJSON.failure(.internalError, code: "internal", message: error.localizedDescription, app: app)
        }
    }

    /// Clone names a runner pool owns, including unused slots up to the fleet's limit, so an orphaned guest is refused too.
    func ephemeralRunnerPool(named name: String) -> RunnerPool? {
        for pool in RunnerPool.allCases {
            let fleet = pools.fleet(pool)
            if fleet.slotNamesInUse.contains(name) {
                return pool
            }
            if fleet.hasTemplate, fleet.slotNames(numberOfMachines: fleet.maximumNumberOfMachines).contains(name) {
                return pool
            }
        }
        return nil
    }

    func commandWentAway() -> Data {
        ControlJSON.failure(
            .refused, code: "cancelled",
            message: "The command stopped waiting before this ran, so nothing was changed.",
            app: app
        )
    }

    /// `images list`: local Tart machines Tartelet can already see. Discovery is left to `vm list`.
    func imagesList() async -> Data {
        await withLocalImages { images in
            reply(ImagesProjection(
                selectedLibrary: ManualMachineID(library: manualMachines.selectedLibrary(), name: "").library,
                images: images, host: HostIdentity.current(), isProtected: { manualMachines.isProtected($0) }
            ))
        }
    }

    /// Every machine name on this Mac a new VM's name must not collide with: the manual VM list and every local image.
    func layoutTakenNames() async -> Set<String> {
        var names = Set(manualMachines.machines.map(\.id.name))
        let templates = Set(RunnerPool.allCases.compactMap { settingsStore[pool: $0, \.virtualMachine].templateName })
        let roles = (try? slots?.taggedRoles()) ?? []
        if let images = try? await manualMachines.localImages(templates: templates, roles: roles) {
            names.formUnion(images.map(\.name))
        }
        return names
    }

    /// `layout check` and `layout plan`: the same machines `images list` reads, judged against the VM layout convention.
    func layoutReply(_ invocation: ControlInvocation) async -> Data {
        let host = HostIdentity.current()
        let needs: VMLayout.HostNeeds?
        switch hostNeeds(invocation, host: host) {
        case let .success(found):
            needs = found
        case let .failure(refusal):
            return refusal.data
        }
        return await withLocalImages { images in
            let machines = layoutMachines(images)
            return invocation.command.words == ["layout", "plan"]
                ? reply(VMLayout.plan(machines, host: host, needs: needs))
                : reply(VMLayout.check(machines, host: host, needs: needs))
        }
    }

    internal struct Refusal: Error {
        var data: Data
    }

    /// The stages that need the host, from `--needs` and `--project`; nil when neither was given.
    internal func hostNeeds(_ invocation: ControlInvocation, host: VMLayout.HostPlace) -> Result<VMLayout.HostNeeds?, Refusal> {
        var traits = ControlCommands.needsTraits(invocation) ?? []
        var evidence: [String] = []
        var asked = invocation.strings["--needs"] != nil
        if let project = invocation.strings["--project"]?.first {
            do {
                let reading = try ProjectTraits.read(at: project)
                traits.formUnion(reading.traits)
                evidence = reading.evidence
                asked = true
            } catch {
                return .failure(Refusal(data: ControlJSON.failure(
                    .refused, code: "projectUnreadable", message: "\(project) is not a folder Tartelet can read.", app: app
                )))
            }
        }
        return .success(asked ? VMLayout.needs(traits: traits, evidence: evidence, host: host) : nil)
    }

    /// The machines `images list` reads, with what the layout also needs: protection, the pool a template serves, the library.
    internal func layoutMachines(_ images: [LocalImage]) -> [VMLayout.Machine] {
        let selected = ManualMachineID(library: manualMachines.selectedLibrary(), name: "").library
        var pools: [String: VMLayout.Pool] = [:]
        for pool in RunnerPool.allCases {
            if let name = settingsStore[pool: pool, \.virtualMachine].templateName, let layoutPool = VMLayout.Pool(rawValue: pool.rawValue) {
                pools[name] = layoutPool
            }
        }
        return images.map { image in
            VMLayout.Machine(
                image, selectedLibrary: selected, isProtected: manualMachines.isProtected(image.name),
                pool: pools[image.name], guestName: manualMachines.launcherNamed(image.name)?.tartGuestName
            )
        }
    }

    /// Reads the local images as `images list` does and answers with `answer`, or with the read's own refusal.
    internal func withLocalImages(_ answer: ([LocalImage]) async -> Data) async -> Data {
        let templates = Set(RunnerPool.allCases.compactMap { settingsStore[pool: $0, \.virtualMachine].templateName })
        let roles: [ManualMachineID]
        do {
            roles = try slots?.taggedRoles() ?? []
        } catch let error as SlotError {
            return ControlJSON.failure(.internalError, code: error.code.rawValue, message: error.message, app: app)
        } catch {
            return ControlJSON.failure(.internalError, code: "internal", message: error.localizedDescription, app: app)
        }
        do {
            return await answer(try await manualMachines.localImages(templates: templates, roles: roles))
        } catch ManualMachineError.tartMissing {
            return ControlJSON.failure(.refused, code: "tartMissing", message: "Tart could not be found", app: app)
        } catch let ManualMachineError.libraryUnavailable(library) {
            return ControlJSON.failure(
                .refused, code: "libraryUnavailable",
                message: "The Tart library \(library) could not be read", app: app
            )
        } catch {
            return ControlJSON.failure(.refused, code: "unavailable", message: error.localizedDescription, app: app)
        }
    }

    func capacity(_ flags: [String: Int]) async -> Data {
        var counts: [RunnerPool: Int] = [:]
        var templates: [RunnerPool: String] = [:]
        for pool in RunnerPool.allCases {
            let given = flags["--\(pool.rawValue.lowercased())"]
            if let given, let maximum = maximumCounts[pool], given > maximum {
                return ControlJSON.failure(.usage, code: "usage", message: "\(pool.title) allows at most \(maximum) virtual machines", app: app)
            }
            counts[pool] = given ?? settingsStore[pool: pool, \.numberOfVirtualMachines]
            templates[pool] = settingsStore[pool: pool, \.virtualMachine].templateName
        }
        do {
            let reading = try await readCapacity(templates)
            let estimate = CapacityEstimate(reading: reading, counts: counts, maximumCounts: maximumCounts)
            return reply(CapacityProjection(estimate, templates: templates, isWhatIf: !flags.isEmpty, host: HostIdentity.current()))
        } catch {
            return ControlJSON.failure(.refused, code: "unavailable", message: error.localizedDescription, app: app)
        }
    }
}

/// Set when the request's task is cancelled. `Task.isCancelled` cannot be read from the task the change runs on, which
/// is deliberately not cancelled with the request.
private final class CommandLeft: @unchecked Sendable {
    private let lock = NSLock()
    private var left = false

    func leave() {
        lock.withLock { left = true }
    }

    func hasLeft() -> Bool {
        lock.withLock { left }
    }
}

private struct SlotsSignal: Equatable {
    var generation: Int
    var state: String
}

extension SettingsDomain.VirtualMachine {
    var templateName: String? {
        if case let .virtualMachine(name) = self {
            return name
        }
        return nil
    }
}

extension ConfigurationState {
    var code: String {
        switch self {
        case .ready:
            "ready"
        case .servedElsewhere:
            "servedElsewhere"
        case .missingVirtualMachine:
            "missingVirtualMachine"
        case .missingSSHCredentials:
            "missingSSHCredentials"
        case .missingGitHubAppId:
            "missingGitHubAppID"
        case .missingGitHubPrivateKey:
            "missingGitHubPrivateKey"
        case .missingGitHubOrganizationName:
            "missingGitHubOrganizationName"
        case .missingGitHubOwnerName:
            "missingGitHubOwnerName"
        case .missingGitHubRepositoryName:
            "missingGitHubRepositoryName"
        }
    }
}

extension ControlService {
    func settingsReply(_ invocation: ControlInvocation) -> Data {
        let reply = SettingsCommands(
            store: settingsStore, gitHub: gitHubCredentialsStore, ssh: sshCredentialsStores, pools: pools,
            isEditorStarted: isEditorStarted, beforeWrite: beforeSettingsWrite, app: app
        ).handle(invocation)
        if invocation.command.words == ["settings", "set"], !invocation.switches.contains("--dry-run"),
           let object = try? JSONSerialization.jsonObject(with: reply) as? [String: Any], object["ok"] as? Bool == true,
           (object["result"] as? [String: Any])?["changed"] as? Bool == true {
            let keys = invocation.arguments.enumerated().compactMap { $0.offset.isMultiple(of: 2) ? $0.element : nil }
            emit("settingsChanged", data: ["keys": keys.joined(separator: ",")])
            if invocation.arguments.contains("launchAtLogin") {
                do {
                    try applyLaunchAtLogin?(settingsStore.launchAtLogin)
                } catch {
                    settingsStore.launchAtLogin.toggle()
                    return ControlJSON.failure(
                        .internalError, code: "writeFailed",
                        message: "The settings write did not finish; the previous settings were restored.",
                        app: app
                    )
                }
            }
        }
        return reply
    }

    func analyticsCommands() -> AnalyticsCommands<Store> {
        AnalyticsCommands(
            app: app, history: jobHistory, telemetry: telemetry, hooks: hookTelemetry, settings: settingsStore,
            inbox: hookInbox, fleet: fleet, fleetSource: fleetSource, hostID: hostID,
            poolMaxima: Dictionary(uniqueKeysWithValues: RunnerPool.allCases.map { ($0, pools.fleet($0).maximumNumberOfMachines) })
        )
    }

    func ops() -> OpsCommands<Store> {
        OpsCommands(
            app: app, settingsStore: settingsStore, pools: pools, manualMachines: manualMachines, jobHistory: jobHistory,
            slots: slots, eventLog: eventLog, logsDirectory: logsDirectory, readCapacity: readCapacity,
            sshCredentialsStores: sshCredentialsStores, gitHubCredentialsStore: gitHubCredentialsStore,
            maximumCounts: maximumCounts, operations: operations, status: { self.status() }, history: { HistoryProjection(self.jobHistory) },
            vmList: {
                await self.manualMachines.refresh()
                return ManualMachinesProjection(self.manualMachines)
            },
            capacity: { await self.capacity([:]) }
        )
    }
}
