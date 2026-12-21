import ControlProtocol
import Foundation
import VirtualMachineDomain

/// `tartelet slots …`: turns each command into one `SlotController` call and its answer into JSON.
@MainActor
struct SlotsCommands {
    let controller: SlotController
    let app: ControlAppInfo
    /// Every machine name on this Mac, so a hint never suggests one that is taken.
    var takenNames: () async -> Set<String> = { [] }

    func handle(_ invocation: ControlInvocation) async -> Data {
        let arguments = invocation.arguments
        let dryRun = invocation.switches.contains("--dry-run")
        let ifGeneration = invocation.counts["--if-generation"]
        let vms = invocation.strings["--vm"] ?? []
        do {
            switch Array(invocation.command.words.dropFirst()) {
            case []:
                return reply(SlotsStatusProjection(try await controller.observe()))
            case ["roles"]:
                return reply(SlotRolesProjection(try await controller.observe()))
            case ["role", "add"]:
                return reply(try await addRole(invocation, dryRun: dryRun, ifGeneration: ifGeneration))
            case ["role", "remove"]:
                return reply(SlotRolesProjection(try await controller.removeRole(arguments[0], dryRun: dryRun, ifGeneration: ifGeneration)))
            case ["role", "restart"]:
                let on = invocation.switches.contains("--on")
                let off = invocation.switches.contains("--off")
                guard on != off else {
                    return usage("slots role restart needs exactly one of --on or --off. Usage: tartelet \(invocation.command.usage)")
                }
                return reply(SlotRolesProjection(try await controller.setRestart(
                    arguments[0], enabled: on, dryRun: dryRun, ifGeneration: ifGeneration
                )))
            case ["set"]:
                guard let pool = invocation.counts["--pool"] else {
                    return usage("slots set needs --pool N. Usage: tartelet \(invocation.command.usage)")
                }
                return reply(SlotsStatusProjection(try await controller.apply(
                    SlotSplit(pool: pool, vms: vms), dryRun: dryRun, ifGeneration: ifGeneration
                )))
            case ["switch"]:
                guard arguments[0] != arguments[1] else {
                    return usage("FROM and TO are both \(arguments[0]); a switch moves a seat between two different holders.")
                }
                return reply(SlotsStatusProjection(try await controller.move(
                    from: arguments[0], to: arguments[1], dryRun: dryRun, ifGeneration: ifGeneration
                )))
            case ["drain"]:
                return reply(SlotsStatusProjection(try await controller.drain(
                    invocation.counts["--seats"], dryRun: dryRun, ifGeneration: ifGeneration
                )))
            case ["use"]:
                return reply(SlotsStatusProjection(try await controller.use(preset: arguments[0], dryRun: dryRun, ifGeneration: ifGeneration)))
            case ["cancel"]:
                return reply(SlotsStatusProjection(try await controller.cancel(dryRun: dryRun, ifGeneration: ifGeneration)))
            case ["preset", "list"]:
                return reply(SlotPresetsProjection(try await controller.observe()))
            case ["preset", "save"]:
                let flagged = invocation.counts["--pool"] != nil || !vms.isEmpty
                let split = flagged ? SlotSplit(pool: invocation.counts["--pool"] ?? 0, vms: vms) : nil
                return reply(SlotPresetsProjection(try await controller.savePreset(
                    arguments[0], split: split, dryRun: dryRun, ifGeneration: ifGeneration
                )))
            case ["preset", "remove"]:
                return reply(SlotPresetsProjection(try await controller.removePreset(
                    arguments[0], dryRun: dryRun, ifGeneration: ifGeneration
                )))
            default:
                return usage("\(invocation.command.name) is not answered by this app")
            }
        } catch let error as SlotError {
            let code = error.code.rawValue
            return ControlJSON.failure(
                ControlCommands.SlotErrors.exit(for: code), code: code, message: error.message, generation: error.generation, app: app
            )
        } catch {
            return ControlJSON.failure(.internalError, code: "internal", message: error.localizedDescription, app: app)
        }
    }

    /// Tags the role, then names the layout convention when the VM's name does not follow it. A role is a macOS VM, so a
    /// conforming name is a `qa-mac-` one, and a run VM is told it is a poor fit; the taken names are the roles already tagged.
    private func addRole(_ invocation: ControlInvocation, dryRun: Bool, ifGeneration: Int?) async throws -> SlotRolesProjection {
        let name = invocation.arguments[0]
        let observation = try await controller.addRole(
            name, assumeMacOS: invocation.switches.contains("--macos"), dryRun: dryRun, ifGeneration: ifGeneration
        )
        let taken = await takenNames().union(observation.config.roles.map(\.name))
        let hints = VMLayout.slotRoleHint(for: name, system: .mac, taken: taken)
        return SlotRolesProjection(observation, hints: hints.isEmpty ? nil : hints)
    }

    private func reply(_ result: some Encodable) -> Data {
        ControlJSON.line(ControlReply(app: app, result: result))
    }

    private func usage(_ message: String) -> Data {
        ControlJSON.failure(.usage, code: "usage", message: message, app: app)
    }
}

struct SlotsStatusProjection: Encodable {
    struct Seats: Encodable {
        var macOS: Int
    }

    struct Plan: Encodable {
        var generation: Int
        var pool: Int
        var vms: [String]
        var updatedAt: Date
    }

    struct Pool: Encodable {
        var running: Int
        var starting: Int
        var busy: Int
        var appliedGeneration: Int
        var reportAgeSeconds: Int
    }

    struct Machine: Encodable {
        var name: String
        var state: String
        var inPlan: Bool
        var restart: Bool
        var restartAttempts: Int
    }

    struct Actual: Encodable {
        var pool: Pool?
        var poolReport: String
        var vms: [Machine]
        var ownPool: Int
        var hostMacOSGuests: Int?
        var outsidePlan: Int?
    }

    struct Step: Encodable {
        var action: String
        var vm: String?
        var ready: Bool
        var detail: String?
    }

    struct Block: Encodable {
        var code: String
        var vm: String?
        var message: String
    }

    var seats: Seats
    var plan: Plan?
    var settledGeneration: Int
    var actual: Actual
    /// Where work runs: the host first, then each role VM.
    var places: [VMLayout.Listed]
    var state: String
    var steps: [Step]
    var blocked: [Block]
    var notes: [String]
    var directory: String
    var dryRun: Bool

    init(_ observation: SlotObservation) {
        let inventory = observation.inventory
        let assessment = observation.assessment
        let wanted = Set(observation.plan?.vms ?? [])
        seats = Seats(macOS: inventory.seats)
        plan = observation.plan.map { Plan(generation: $0.generation, pool: $0.externalPool.macOS, vms: $0.vms, updatedAt: $0.updatedAt) }
        settledGeneration = observation.config.settledGeneration
        var pool: Pool?
        var poolReport: String
        switch inventory.pool {
        case .missing:
            poolReport = "missing"
        case .unreadable:
            poolReport = "unreadable"
        case let .report(report):
            let age = Int(observation.now.timeIntervalSince(report.updatedAt))
            poolReport = Double(age) > SlotPlanner.reportStaleAfter ? "stale" : "fresh"
            pool = Pool(
                running: report.macOS.running, starting: report.macOS.starting, busy: report.macOS.busy,
                appliedGeneration: report.appliedGeneration, reportAgeSeconds: age
            )
        }
        actual = Actual(
            pool: pool,
            poolReport: poolReport,
            vms: inventory.roles.map {
                Machine(
                    name: $0.name, state: Self.name(of: $0.state), inPlan: wanted.contains($0.name),
                    restart: observation.config.restart.contains($0.name),
                    restartAttempts: observation.restarts[$0.name]?.attempts ?? 0
                )
            },
            ownPool: inventory.ownPoolSeats,
            hostMacOSGuests: inventory.hostMacOSGuests,
            outsidePlan: assessment?.outsidePlan
        )
        places = [VMLayout.Listed.host(HostIdentity.current())] + actual.vms.map {
            VMLayout.Listed(where: "vm", name: $0.name, system: "darwin", state: $0.state, detail: "slots role")
        }
        state = assessment?.state.rawValue ?? SlotAssessment.State.settled.rawValue
        steps = assessment?.steps.map { Step(action: $0.action.rawValue, vm: $0.vm, ready: $0.ready, detail: $0.detail) } ?? []
        blocked = assessment?.blocked.map { Block(code: $0.code.rawValue, vm: $0.vm, message: $0.message) } ?? []
        notes = (assessment?.notes ?? ["There is no plan yet: `tartelet slots set` or `tartelet slots use` writes one."])
            + observation.hidden.compactMap(\.note)
        directory = observation.directory
        dryRun = observation.dryRun
    }

    static func name(of state: SlotRoleState) -> String {
        switch state {
        case .running:
            "running"
        case .stopped:
            "stopped"
        case .starting:
            "starting"
        case .stopping:
            "stopping"
        case .unavailable:
            "unavailable"
        }
    }
}

struct SlotRolesProjection: Encodable {
    struct Role: Encodable {
        var name: String
        var source: String
        var library: String?
        var os: String?
        var cpuCount: Int?
        var memoryBytes: UInt64?
        var state: String
        var inPlan: Bool
        var restart: Bool
    }

    var roles: [Role]
    var dryRun: Bool
    /// A non-fatal hint, such as a conforming name for a role named outside the VM layout convention.
    var hints: [String]?

    init(_ observation: SlotObservation, hints: [String]? = nil) {
        self.hints = hints
        let wanted = Set(observation.plan?.vms ?? [])
        let states = Dictionary(observation.inventory.roles.map { ($0.name, $0.state) }) { first, _ in first }
        roles = observation.config.roles.map { id in
            let machine = observation.machines[id.name]
            let spec = machine?.spec
            return Role(
                name: id.name,
                source: id.isLauncher ? "launcher" : "tart",
                library: id.isLauncher ? nil : id.library,
                os: id.isLauncher && spec?.os == .other ? nil : spec.map { $0.os == .macOS ? "macOS" : $0.os.rawValue },
                cpuCount: spec?.cpuCount,
                memoryBytes: spec?.memoryBytes,
                state: states[id.name].map(SlotsStatusProjection.name) ?? "unavailable",
                inPlan: wanted.contains(id.name),
                restart: observation.config.restart.contains(id.name)
            )
        }
        dryRun = observation.dryRun
    }
}

struct SlotPresetsProjection: Encodable {
    struct Preset: Encodable {
        var name: String
        var pool: Int
        var vms: [String]
        var active: Bool
    }

    var presets: [Preset]
    var dryRun: Bool

    init(_ observation: SlotObservation) {
        let current = observation.plan?.split
        presets = observation.config.presets.map { preset in
            Preset(name: preset.name, pool: preset.pool, vms: preset.vms, active: current.map(preset.split.isSame) ?? false)
        }
        dryRun = observation.dryRun
    }
}
