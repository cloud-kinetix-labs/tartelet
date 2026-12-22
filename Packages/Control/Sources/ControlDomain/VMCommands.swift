import ControlProtocol
import Foundation
import SettingsDomain
import VirtualMachineDomain

/// `tartelet vm add|copy|remove|protect|launcher|prune`: the same ManualMachines calls the Settings window uses,
/// and leftover runner clones the fleets no longer own.
@MainActor
struct VMCommands<Store: SettingsStore> {
    let manualMachines: ManualMachines
    let settingsStore: Store
    let pools: VirtualMachinePools
    let slots: SlotController?
    let app: ControlAppInfo
    /// Every machine name on this Mac, so a hint never suggests one that is taken.
    var takenNames: () async -> Set<String> = { [] }

    func handle(_ invocation: ControlInvocation) async -> Data {
        guard !Task.isCancelled else {
            return cancelled()
        }
        // Discovery can prune the very reference being removed, even on a dry run.
        if invocation.command.words != ["vm", "remove"] {
            await manualMachines.refresh()
        }
        guard !Task.isCancelled else {
            return cancelled()
        }
        if let problem = manualMachines.storeProblem {
            return failure(.internalError, code: "storeProblem", message: problem)
        }
        let dryRun = invocation.switches.contains("--dry-run")
        do {
            switch invocation.command.words {
            case ["vm", "add"]:
                return try await add(invocation, dryRun: dryRun)
            case ["vm", "copy"]:
                return try await copy(invocation, dryRun: dryRun)
            case ["vm", "remove"]:
                return try remove(invocation.arguments[0], dryRun: dryRun)
            case ["vm", "protect"]:
                return try protect(invocation, dryRun: dryRun)
            case ["vm", "launcher"]:
                return try await launcher(invocation, dryRun: dryRun)
            case ["vm", "prune"]:
                return try await prune(dryRun: dryRun)
            default:
                return ControlJSON.failure(.usage, code: "usage", message: "\(invocation.command.name) is not answered by this app", app: app)
            }
        } catch let refusal as RemovalRefusal {
            return failure(refusal.exit, code: refusal.code, message: refusal.reason + refusal.next)
        } catch let error as ManualMachineError {
            return map(error)
        } catch {
            return ControlJSON.failure(.internalError, code: "internal", message: error.localizedDescription, app: app)
        }
    }

    func staleReferences(_ ids: [ManualMachineID]) -> [VMLayout.StaleReference] {
        guard !ids.isEmpty else {
            return []
        }
        let plan = Result { try slots?.currentPlan() }
        return ids.map { id in
            let reason: String?
            do {
                let target = try removalTarget(id.name, plan: plan)
                reason = target.id == id ? nil : "The name now refers to another VM."
            } catch let refusal as RemovalRefusal {
                reason = refusal.reason
            } catch {
                reason = "The current slots plan could not be checked."
            }
            return VMLayout.StaleReference(name: id.name, library: id.library, removalBlockedBy: reason)
        }
    }
}

private extension VMCommands {
    func add(_ invocation: ControlInvocation, dryRun: Bool) async throws -> Data {
        let name = invocation.arguments[0]
        if invocation.switches.contains("--launcher") {
            return try await addLauncher(name, invocation, dryRun: dryRun)
        }
        if invocation.strings["--start"] != nil || invocation.strings["--stop"] != nil || invocation.strings["--status"] != nil {
            return usage("vm add needs --launcher to take --start, --stop or --status.")
        }
        if let launcher = manualMachines.launcherClaiming(name) {
            return failure(
                .refused, code: "hiddenByLauncher",
                message: "\(name) is the Tart machine of launcher VM \(launcher.name) and is shown on that VM's row."
            )
        }
        let library = invocation.strings["--library"]?.first ?? manualMachines.selectedLibrary()
        let id = ManualMachineID(library: library, name: name)
        if let existing = manualMachines.machines.first(where: { $0.id == id }) {
            return await added(existing, alreadyPresent: true, dryRun: dryRun)
        }
        if manualMachines.machines.contains(where: { $0.id.name == name && $0.id != id }) {
            return failure(.refused, code: "duplicate", message: "A manual VM named \(name) is already on the list.")
        }
        let listedNames: [String: TartMachineState]
        do {
            listedNames = try await manualMachines.machines(inLibrary: library)
        } catch {
            throw error
        }
        guard let tartState = listedNames[name] else {
            return failure(.refused, code: "unknownMachine", message: "Tart lists no machine named \(name) in that library.")
        }
        if dryRun {
            try await manualMachines.addReference(library: library, name: name, dryRun: true)
            let selected = ManualMachineID(library: library, name: name).library
                == ManualMachineID(library: manualMachines.selectedLibrary(), name: name).library
            let preview = ManualMachine(
                id: id, ownership: .external, state: previewState(tartState),
                spec: nil, isInSelectedLibrary: selected,
                isProtected: manualMachines.isProtected(name)
            )
            return await added(preview, alreadyPresent: false, dryRun: true)
        }
        try await manualMachines.addReference(library: library, name: name)
        guard let machine = manualMachines.machine(id) ?? manualMachines.machines.first(where: { $0.id.name == name }) else {
            return failure(.internalError, code: "internal", message: "\(name) was added but is not on the list.")
        }
        return await added(machine, alreadyPresent: false, dryRun: false)
    }

    func addLauncher(_ name: String, _ invocation: ControlInvocation, dryRun: Bool) async throws -> Data {
        if invocation.strings["--library"] != nil {
            return usage("vm add --launcher does not take --library.")
        }
        guard let start = invocation.strings["--start"]?.first,
              let stop = invocation.strings["--stop"]?.first,
              let status = invocation.strings["--status"]?.first else {
            return usage("vm add --launcher needs --start, --stop and --status.")
        }
        let machine = LauncherMachine(
            name: name,
            startCommand: start,
            stopCommand: stop,
            statusCommand: status,
            cpuCount: invocation.counts["--cpus"] ?? 4,
            memoryBytes: UInt64(invocation.counts["--memory"] ?? 8) << 30,
            guestName: invocation.strings["--guest-name"]?.first,
            os: Self.launcherOS(invocation.strings["--os"]?.first)
        )
        if let existing = manualMachines.launcherNamed(name) {
            if existing == machine {
                await manualMachines.refresh()
                guard let row = manualMachines.machine(existing.id) else {
                    return failure(.internalError, code: "internal", message: "\(name) is saved but is not on the list.")
                }
                return await added(row, alreadyPresent: true, dryRun: dryRun)
            }
            return failure(.refused, code: "duplicate", message: "A launcher VM named \(name) is already on the list.")
        }
        if manualMachines.machines.contains(where: { $0.id.name == name }) {
            return failure(.refused, code: "duplicate", message: "A manual VM named \(name) is already on the list.")
        }
        if let problem = machine.problem(existing: [], reserved: []) {
            return failure(.refused, code: "invalidLauncher", message: problem)
        }
        if dryRun {
            try await manualMachines.addLauncher(machine, dryRun: true)
            let preview = ManualMachine(
                id: machine.id, ownership: .launcher, state: .stopped, spec: machine.spec,
                isInSelectedLibrary: false, isProtected: manualMachines.isProtected(name)
            )
            return await added(preview, alreadyPresent: false, dryRun: true)
        }
        try await manualMachines.addLauncher(machine)
        guard let row = manualMachines.machine(machine.id) else {
            return failure(.internalError, code: "internal", message: "\(name) was added but is not on the list.")
        }
        return await added(row, alreadyPresent: false, dryRun: false)
    }

    func copy(_ invocation: ControlInvocation, dryRun: Bool) async throws -> Data {
        let source = invocation.arguments[0]
        guard let named = invocation.strings["--as"]?.first else {
            return usage("vm copy needs --as NAME. Usage: tartelet \(invocation.command.usage)")
        }
        var sourceSystem = manualMachines.machines.first { $0.id.name == source }?.spec?.os
        if sourceSystem == nil {
            sourceSystem = (try? await manualMachines.localImages(templates: [], roles: []))?.first { $0.name == source }?.spec?.os
        }
        try await manualMachines.createCopy(of: source, named: named, dryRun: dryRun)
        return await reply(CopyProjection(
            name: named, ownership: "persistentCopy", source: source, dryRun: dryRun, hints: layoutHints(for: named, os: sourceSystem)
        ))
    }

    /// The reply to an add, with a non-fatal hint when the name does not follow the layout convention.
    func added(_ machine: ManualMachine, alreadyPresent: Bool, dryRun: Bool) async -> Data {
        await reply(AddProjection(
            machine: listed(machine), alreadyPresent: alreadyPresent, dryRun: dryRun,
            hints: layoutHints(
                for: machine.id.name, os: machine.spec?.os, role: machine.isProtected ? .run : nil, isLauncher: machine.id.isLauncher
            )
        ))
    }

    /// A non-fatal hint when a new VM's name does not follow the layout convention; the name is never refused.
    func layoutHints(for name: String, os: GuestOS?, role: VMLayout.Role? = nil, isLauncher: Bool = false) async -> [String]? {
        let system: VMLayout.System? = switch os {
        case .macOS?:
            .mac
        case .linux?:
            .lnx
        case .other?, nil:
            isLauncher ? .lnx : nil
        }
        return VMLayout.hint(for: name, system: system, taken: await takenNames(), role: role).map { [$0] }
    }

    func remove(_ name: String, dryRun: Bool) throws -> Data {
        let machine = try removalTarget(name, plan: Result { try slots?.currentPlan() })
        if !dryRun {
            manualMachines.remove(machine.id)
            if let problem = manualMachines.storeProblem {
                return failure(.internalError, code: "storeProblem", message: problem)
            }
        }
        return reply(RemoveProjection(name: name, ownership: machine.ownership.rawValue, files: "kept", dryRun: dryRun))
    }

    func protect(_ invocation: ControlInvocation, dryRun: Bool) throws -> Data {
        let name = invocation.arguments[0]
        let state = invocation.arguments.dropFirst().first
        if let state, state != "on", state != "off" {
            return usage("vm protect STATE is on or off. Usage: tartelet \(invocation.command.usage)")
        }
        guard canProtect(name) else {
            return failure(.usage, code: "notFound", message: "No manual VM, launcher VM or saved pool template is named \(name).")
        }
        let currently = manualMachines.isProtected(name)
        let wanted: Bool
        switch state {
        case "on":
            wanted = true
        case "off":
            wanted = false
        default:
            return reply(ProtectProjection(name: name, protected: currently, dryRun: false))
        }
        if !dryRun, wanted != currently {
            try manualMachines.setProtected(name, wanted)
        }
        return reply(ProtectProjection(name: name, protected: dryRun ? wanted : manualMachines.isProtected(name), dryRun: dryRun))
    }

    func prune(dryRun: Bool) async throws -> Data {
        let templates = poolTemplatesByPool()
        let roles: [ManualMachineID]
        do {
            roles = try slots?.taggedRoles() ?? []
        } catch let error as SlotError {
            return failure(.internalError, code: error.code.rawValue, message: error.message)
        } catch {
            return failure(.internalError, code: "internal", message: error.localizedDescription)
        }
        let orphans: [OrphanedRunnerClone]
        do {
            orphans = try await manualMachines.orphanedRunnerClones(
                templates: templates,
                ownedCloneNames: ownedCloneNames(),
                roleNames: Set(roles.map(\.name))
            )
        } catch ManualMachineError.tartMissing {
            return failure(.refused, code: "tartMissing", message: "Tart could not be found")
        } catch let ManualMachineError.libraryUnavailable(library) {
            return failure(.refused, code: "libraryUnavailable", message: "The Tart library \(library) could not be read")
        } catch {
            return failure(.refused, code: "unavailable", message: error.localizedDescription)
        }
        if dryRun {
            return reply(PruneProjection(dryRun: true, orphans: orphans, deleted: [], failed: []))
        }
        var deleted: [OrphanedRunnerClone] = []
        var failed: [FailedClone] = []
        for orphan in orphans {
            let stillOwned = ownedCloneNames()
            let stillOrphaned: [OrphanedRunnerClone]
            do {
                stillOrphaned = try await manualMachines.orphanedRunnerClones(
                    templates: templates,
                    ownedCloneNames: stillOwned,
                    roleNames: Set(roles.map(\.name))
                )
            } catch {
                failed.append(FailedClone(orphan, message: error.localizedDescription))
                continue
            }
            // A pool start can claim the name while Tart's list is awaited, so ownership is read again after it.
            guard stillOrphaned.contains(where: { $0.name == orphan.name }), !ownedCloneNames().contains(orphan.name) else {
                continue
            }
            do {
                try await manualMachines.deleteOrphanedClone(named: orphan.name)
                deleted.append(orphan)
            } catch {
                failed.append(FailedClone(orphan, message: error.localizedDescription))
            }
        }
        if !failed.isEmpty {
            let names = failed.map(\.name).joined(separator: ", ")
            var reasons = failed.map { "\($0.name): \($0.message)" }
            reasons += deleted.map { "deleted \($0.name)" }
            return ControlJSON.failure(
                .refused, code: "deleteFailed",
                message: "Could not delete orphaned runner clone \(names).",
                reasons: reasons,
                app: app
            )
        }
        return reply(PruneProjection(dryRun: false, orphans: orphans, deleted: deleted, failed: []))
    }

    func ownedCloneNames() -> Set<String> {
        RunnerPool.allCases.reduce(into: Set<String>()) { names, pool in
            names.formUnion(pools.fleet(pool).slotNamesInUse)
        }
    }

    func poolTemplatesByPool() -> [RunnerPool: String] {
        Dictionary(uniqueKeysWithValues: RunnerPool.allCases.compactMap { pool in
            settingsStore[pool: pool, \.virtualMachine].templateName.map { (pool, $0) }
        })
    }

    func launcher(_ invocation: ControlInvocation, dryRun: Bool) async throws -> Data {
        let name = invocation.arguments[0]
        guard let existing = manualMachines.launcherNamed(name) else {
            if manualMachines.machines.contains(where: { $0.id.name == name }) {
                return failure(.refused, code: "notLauncher", message: "\(name) is a Tart machine, not a launcher VM.")
            }
            return failure(.usage, code: "notFound", message: "No launcher VM is named \(name).")
        }
        let changing = Self.launcherWouldChange(invocation)
        var updated = existing
        Self.applyLauncherFlags(invocation, to: &updated)
        if changing {
            if let problem = updated.problem(existing: [], reserved: []) {
                return failure(.refused, code: "invalidLauncher", message: problem)
            }
            try await manualMachines.updateLauncher(updated, dryRun: dryRun)
        }
        let shown = changing ? updated : existing
        return reply(LauncherProjection(shown, dryRun: dryRun))
    }

    struct RemovalRefusal: Error {
        var exit: ControlExit = .refused
        let code: String
        let reason: String
        var next: String = ""
    }

    func removalTarget(_ name: String, plan: Result<SlotPlan?, Error>) throws -> ManualMachineReference {
        if manualMachines.storeProblem != nil {
            throw RemovalRefusal(exit: .internalError, code: "storeProblem", reason: "The saved VM list needs repair.")
        }
        if let launcher = manualMachines.launcherClaiming(name), launcher.name != name {
            throw RemovalRefusal(
                code: "hiddenByLauncher", reason: "\(name) is the Tart machine of launcher VM \(launcher.name).",
                next: " Remove \(launcher.name) instead."
            )
        }
        let matches = manualMachines.listedReferences(named: name)
        guard let machine = matches.first else {
            throw RemovalRefusal(exit: .usage, code: "notFound", reason: "No manual VM is named \(name).", next: " `tartelet vm list` shows them.")
        }
        guard matches.count == 1 else {
            throw RemovalRefusal(exit: .usage, code: "ambiguous", reason: "More than one manual VM is named \(name), so none was changed.")
        }
        if manualMachines.isProtected(name) {
            throw RemovalRefusal(
                code: "protected", reason: "\(name) is protected.", next: " Run `tartelet vm protect \(name) off` before removing it."
            )
        }
        if try plan.get()?.vms.contains(name) == true {
            throw RemovalRefusal(
                code: "roleInPlan", reason: "The current slots plan gives \(name) a seat.", next: " Remove that seat before removing the VM."
            )
        }
        if poolTemplates().contains(name) {
            throw RemovalRefusal(
                code: "templateInUse", reason: "A saved pool setting uses \(name) as its template.", next: " Change the template before removing it."
            )
        }
        return machine
    }

    func canProtect(_ name: String) -> Bool {
        manualMachines.machines.contains { $0.id.name == name } || poolTemplates().contains(name) || manualMachines.isProtected(name)
    }

    func poolTemplates() -> Set<String> {
        Set(RunnerPool.allCases.compactMap { settingsStore[pool: $0, \.virtualMachine].templateName })
    }

    func listed(_ machine: ManualMachine) -> ManualMachinesProjection.Machine {
        ManualMachinesProjection.machine(machine)
    }

    func previewState(_ state: TartMachineState) -> ManualMachineState {
        switch state {
        case .running:
            .running
        case .stopped:
            .stopped
        case .suspended:
            .suspended
        }
    }

    static func launcherWouldChange(_ invocation: ControlInvocation) -> Bool {
        invocation.strings["--start"] != nil || invocation.strings["--stop"] != nil
            || invocation.strings["--status"] != nil || invocation.strings["--guest-name"] != nil || invocation.strings["--os"] != nil
            || invocation.counts["--cpus"] != nil || invocation.counts["--memory"] != nil
    }

    /// `linux` or `macos` as `--os` takes them; anything else is not an OS.
    static func launcherOS(_ text: String?) -> GuestOS? {
        switch text?.lowercased() {
        case "linux":
            .linux
        case "macos", "mac", "darwin":
            .macOS
        default:
            nil
        }
    }

    static func applyLauncherFlags(_ invocation: ControlInvocation, to machine: inout LauncherMachine) {
        if let start = invocation.strings["--start"]?.first {
            machine.startCommand = start
        }
        if let stop = invocation.strings["--stop"]?.first {
            machine.stopCommand = stop
        }
        if let status = invocation.strings["--status"]?.first {
            machine.statusCommand = status
        }
        if let guest = invocation.strings["--guest-name"]?.first {
            machine.guestName = guest
        }
        if let os = invocation.strings["--os"]?.first {
            machine.os = launcherOS(os)
        }
        if let cpus = invocation.counts["--cpus"] {
            machine.cpuCount = cpus
        }
        if let memory = invocation.counts["--memory"] {
            machine.memoryBytes = UInt64(memory) << 30
        }
    }

    func map(_ error: ManualMachineError) -> Data {
        switch error {
        case let .invalidName(reason):
            ControlJSON.failure(.usage, code: "invalidName", message: reason, app: app)
        case let .unqualifiedSource(reason), let .unavailable(reason):
            ControlJSON.failure(.refused, code: "refused", message: reason, app: app)
        default:
            ControlJSON.failure(.refused, code: "refused", message: error.localizedDescription, app: app)
        }
    }

    func reply(_ result: some Encodable) -> Data {
        ControlJSON.line(ControlReply(app: app, result: result))
    }

    func failure(_ exit: ControlExit, code: String, message: String) -> Data {
        ControlJSON.failure(exit, code: code, message: message, app: app)
    }

    func usage(_ message: String) -> Data {
        ControlJSON.failure(.usage, code: "usage", message: message, app: app)
    }

    func cancelled() -> Data {
        ControlJSON.failure(
            .refused, code: "cancelled",
            message: "The command stopped waiting before this ran, so nothing was changed.",
            app: app
        )
    }
}

private struct AddProjection: Encodable {
    var machine: ManualMachinesProjection.Machine
    var alreadyPresent: Bool
    var dryRun: Bool
    var hints: [String]?
}

private struct CopyProjection: Encodable {
    var name: String
    var ownership: String
    var source: String
    var dryRun: Bool
    var hints: [String]?
}

private struct RemoveProjection: Encodable {
    var name: String
    var ownership: String
    var files: String
    var dryRun: Bool
}

private struct ProtectProjection: Encodable {
    var name: String
    var protected: Bool
    var dryRun: Bool
}

private struct PruneProjection: Encodable {
    var dryRun: Bool
    var orphans: [OrphanedCloneProjection]
    var deleted: [OrphanedCloneProjection]
    var failed: [FailedClone]

    init(dryRun: Bool, orphans: [OrphanedRunnerClone], deleted: [OrphanedRunnerClone], failed: [FailedClone]) {
        self.dryRun = dryRun
        self.orphans = orphans.map(OrphanedCloneProjection.init)
        self.deleted = deleted.map(OrphanedCloneProjection.init)
        self.failed = failed
    }
}

private struct OrphanedCloneProjection: Encodable {
    var name: String
    var pool: String
    var reason: String

    init(_ clone: OrphanedRunnerClone) {
        name = clone.name
        pool = clone.pool.rawValue
        reason = clone.reason
    }
}

private struct FailedClone: Encodable {
    var name: String
    var pool: String
    var reason: String
    var message: String

    init(_ clone: OrphanedRunnerClone, message: String) {
        name = clone.name
        pool = clone.pool.rawValue
        reason = clone.reason
        self.message = message
    }
}

private struct LauncherProjection: Encodable {
    var name: String
    var start: String
    var stop: String
    var status: String
    var guestName: String?
    var os: String?
    var cpus: Int
    var memoryGiB: Int
    var dryRun: Bool

    init(_ machine: LauncherMachine, dryRun: Bool) {
        name = machine.name
        start = machine.startCommand
        stop = machine.stopCommand
        status = machine.statusCommand
        guestName = machine.guestName
        os = machine.os?.rawValue
        cpus = machine.cpuCount
        memoryGiB = Int(machine.memoryBytes >> 30)
        self.dryRun = dryRun
    }
}
