import Foundation

public struct SlotError: LocalizedError, Equatable {
    public enum Code: String, CaseIterable, Sendable {
        case invalidSplit
        case notFound
        case ambiguous
        case reservedName
        case invalidName
        case roleInUse
        case notMacOS
        case notManaged
        case planPending
        case seatOutsidePlan
        case noPlan
        case notInPlan
        case alreadyInPlan
        case planUnwritable
        case storeUnreadable
    }

    public var code: Code
    public var message: String

    public init(_ code: Code, _ message: String) {
        self.code = code
        self.message = message
    }

    public var errorDescription: String? {
        message
    }
}

/// What the app knows about its slots at one moment.
public struct SlotObservation: Sendable {
    public var directory: String
    public var config: SlotsConfig
    public var plan: SlotPlan?
    public var inventory: SlotInventory
    /// The plan judged against what runs. Once its generation has settled the app no longer acts on it, so what changed
    /// since is reported as notes and the state stays settled.
    public var assessment: SlotAssessment?
    /// The role VMs as Tartelet lists them, by role name.
    public var machines: [String: ManualMachine]
    public var now: Date
    public var dryRun = false

    public var isCarriedOut: Bool {
        plan.map { $0.generation <= config.settledGeneration } ?? false
    }
}

/// Keeps the slot plan and carries it out. It starts and stops only VMs tagged as roles, through the same calls as the
/// Settings window, so the same capacity check and the same refusals apply, and it never forces a stop.
@MainActor
public final class SlotController {
    public static let reservedNames: Set<String> = ["pool", "off"]

    private let store: SlotStore
    private let manualMachines: ManualMachines
    private let macOSGuests: @MainActor () async -> Int?
    private let ownPoolSeats: @MainActor () -> Int
    private let now: @MainActor () -> Date
    private let planSaved: @MainActor () -> Void
    private let seats: Int
    private let retryAfter: TimeInterval
    private var failures: [String: SlotFailure] = [:]
    private var failuresGeneration = 0
    private var isTicking = false
    private var tickAgain = false

    public init(
        store: SlotStore,
        manualMachines: ManualMachines,
        macOSGuests: @escaping @MainActor () async -> Int?,
        ownPoolSeats: @escaping @MainActor () -> Int,
        now: @escaping @MainActor () -> Date = Date.init,
        planSaved: @escaping @MainActor () -> Void = {},
        seats: Int = SlotPlanner.macOSSeats,
        retryAfter: TimeInterval = 60
    ) {
        self.store = store
        self.manualMachines = manualMachines
        self.macOSGuests = macOSGuests
        self.ownPoolSeats = ownPoolSeats
        self.now = now
        self.planSaved = planSaved
        self.seats = seats
        self.retryAfter = retryAfter
    }

    public func observe() async throws -> SlotObservation {
        let config: SlotsConfig
        let plan: SlotPlan?
        do {
            config = try store.loadConfig()
            plan = try store.loadPlan()
        } catch {
            throw SlotError(.storeUnreadable, "The slot files in \(store.directory) cannot be read (\(error.localizedDescription)). Nothing was changed.")
        }
        await manualMachines.refresh()
        let host = await macOSGuests()
        if let plan, plan.generation != failuresGeneration {
            failures = [:]
            failuresGeneration = plan.generation
        }
        var machines: [String: ManualMachine] = [:]
        for id in config.roles {
            machines[id.name] = manualMachines.machine(id)
        }
        let inventory = SlotInventory(
            seats: seats,
            roles: config.roles.map { SlotRoleObservation(name: $0.name, state: Self.state(machines[$0.name])) },
            pool: store.readReport(),
            hostMacOSGuests: host,
            ownPoolSeats: ownPoolSeats(),
            failures: failures
        )
        var observation = SlotObservation(
            directory: store.directory, config: config, plan: plan, inventory: inventory, machines: machines, now: now()
        )
        observation.assessment = assessment(of: observation)
        return observation
    }

    /// Saves `split` as the next generation, or with `dryRun` only judges it. A newer write replaces a pending one.
    public func apply(_ split: SlotSplit, dryRun: Bool) async throws -> SlotObservation {
        try await write(observe(), split: split, dryRun: dryRun)
    }

    /// Moves one seat from `from` to `to`: `pool`, `off` or a role.
    public func move(from: String, to: String, dryRun: Bool) async throws -> SlotObservation {
        let observation = try await observe()
        var split = try currentSplit(observation)
        let roles = Set(observation.config.roles.map(\.name))
        for name in [from, to] where !Self.reservedNames.contains(name) && !roles.contains(name) {
            throw SlotError(.notFound, "No role is named \(name). `tartelet slots roles` lists them; `pool` and `off` are the others.")
        }
        switch from {
        case "pool":
            guard split.pool > 0 else {
                throw SlotError(.notInPlan, "The plan gives the pool no seat to move.")
            }
            split.pool -= 1
        case "off":
            guard split.seats + observation.inventory.ownPoolSeats < seats else {
                throw SlotError(.invalidSplit, "No seat is off: the plan already uses all \(seats).")
            }
        default:
            guard let index = split.vms.firstIndex(of: from) else {
                throw SlotError(.notInPlan, "\(from) has no seat in the plan.")
            }
            split.vms.remove(at: index)
        }
        switch to {
        case "pool":
            split.pool += 1
        case "off":
            break
        default:
            guard !split.vms.contains(to) else {
                throw SlotError(.alreadyInPlan, "\(to) already has a seat in the plan.")
            }
            split.vms.append(to)
        }
        return try write(observation, split: split, dryRun: dryRun)
    }

    /// Lowers the pool's seats by `count`, all of them when nil, to off. Running jobs finish; nothing new starts.
    public func drain(_ count: Int?, dryRun: Bool) async throws -> SlotObservation {
        let observation = try await observe()
        var split = try currentSplit(observation)
        let count = count ?? split.pool
        guard count <= split.pool else {
            throw SlotError(.invalidSplit, "The plan gives the pool \(split.pool) seat(s), so \(count) cannot be drained.")
        }
        split.pool -= count
        return try write(observation, split: split, dryRun: dryRun)
    }

    public func use(preset name: String, dryRun: Bool) async throws -> SlotObservation {
        let observation = try await observe()
        guard let preset = observation.config.presets.first(where: { $0.name == name }) else {
            throw SlotError(.notFound, "No preset is named \(name). `tartelet slots preset list` lists them.")
        }
        return try write(observation, split: preset.split, dryRun: dryRun)
    }

    /// Withdraws a pending switch: the plan becomes what runs now, as a new generation. A VM already asked to shut down
    /// is left out, because the request cannot be taken back. Nothing is written when the plan has settled.
    public func cancel(dryRun: Bool) async throws -> SlotObservation {
        let observation = try await observe()
        guard let plan = observation.plan else {
            throw SlotError(.noPlan, "There is no plan to cancel.")
        }
        guard !observation.isCarriedOut, observation.assessment?.state != .settled else {
            return observation
        }
        let vms = observation.inventory.roles.filter { $0.state == .running || $0.state == .starting }.map(\.name)
        let room = max(0, seats - observation.inventory.ownPoolSeats - vms.count)
        let pool = observation.assessment?.poolGuests ?? plan.externalPool.macOS
        return try write(observation, split: SlotSplit(pool: min(pool, room), vms: vms), dryRun: dryRun, checkOutside: false)
    }

    public func addRole(_ name: String, assumeMacOS: Bool, dryRun: Bool) async throws -> SlotObservation {
        var observation = try await observe()
        guard !Self.reservedNames.contains(name) else {
            throw SlotError(.reservedName, "\(name) names the pool or an unused seat, so it cannot be a role.")
        }
        let matches = manualMachines.machines.filter { $0.id.name == name }
        guard let machine = matches.first, matches.count == 1 else {
            throw matches.isEmpty
                ? SlotError(.notFound, "No manual VM is named \(name). `tartelet vm list` shows them.")
                : SlotError(.ambiguous, "More than one manual VM is named \(name), so none was tagged.")
        }
        try Self.requireRoleCapable(machine, assumeMacOS: assumeMacOS)
        if let plan = observation.plan, !observation.isCarriedOut, machine.state != .stopped {
            throw SlotError(
                .planPending,
                "Generation \(plan.generation) is still being carried out and would stop \(name). Wait for it to settle, or cancel it, first."
            )
        }
        guard !observation.config.roles.contains(machine.id) else {
            return observation
        }
        observation.config.roles.append(machine.id)
        observation.machines[name] = machine
        try saveConfig(observation.config, dryRun: dryRun)
        observation.dryRun = dryRun
        return observation
    }

    public func removeRole(_ name: String, dryRun: Bool) async throws -> SlotObservation {
        var observation = try await observe()
        guard observation.config.roles.contains(where: { $0.name == name }) else {
            throw SlotError(.notFound, "No role is named \(name). `tartelet slots roles` lists them.")
        }
        if let plan = observation.plan, plan.vms.contains(name) {
            throw SlotError(.roleInUse, "The plan gives \(name) a seat. Switch it off first, for example `tartelet slots switch \(name) pool`.")
        }
        observation.config.roles.removeAll { $0.name == name }
        observation.machines[name] = nil
        try saveConfig(observation.config, dryRun: dryRun)
        observation.dryRun = dryRun
        return observation
    }

    /// Saves `split` under `name`, or the current plan when `split` is nil. A preset of that name is replaced.
    public func savePreset(_ name: String, split: SlotSplit?, dryRun: Bool) async throws -> SlotObservation {
        var observation = try await observe()
        if let problem = ManualMachineName.problem(name, existing: [], reserved: []) {
            throw SlotError(.invalidName, problem)
        }
        let split = try split ?? currentSplit(observation)
        try validate(split, observation, ownPoolSeats: 0, checkOutside: false)
        observation.config.presets.removeAll { $0.name == name }
        observation.config.presets.append(SlotPreset(name: name, split: split))
        try saveConfig(observation.config, dryRun: dryRun)
        observation.dryRun = dryRun
        return observation
    }

    public func removePreset(_ name: String, dryRun: Bool) async throws -> SlotObservation {
        var observation = try await observe()
        guard observation.config.presets.contains(where: { $0.name == name }) else {
            throw SlotError(.notFound, "No preset is named \(name). `tartelet slots preset list` lists them.")
        }
        observation.config.presets.removeAll { $0.name == name }
        try saveConfig(observation.config, dryRun: dryRun)
        observation.dryRun = dryRun
        return observation
    }

    /// One pass of carrying out the plan: every ready stop, then at most one start, re-judged on the next pass. Acts on a
    /// generation only until it settles, and only on role VMs.
    public func tick() async {
        guard !isTicking else {
            tickAgain = true
            return
        }
        isTicking = true
        defer { isTicking = false }
        repeat {
            tickAgain = false
            await carryOut()
        } while tickAgain
    }

    /// Ticks every `interval` until cancelled.
    public func run(every interval: Duration) async {
        while !Task.isCancelled {
            await tick()
            try? await Task.sleep(for: interval)
        }
    }
}

private extension SlotController {
    static func state(_ machine: ManualMachine?) -> SlotRoleState {
        guard let machine else {
            return .unavailable("Tartelet no longer lists it")
        }
        switch machine.state {
        case .running:
            return .running
        case .stopped:
            return .stopped
        case .starting:
            return .starting
        case .stopping:
            return .stopping
        case .suspended:
            return .unavailable("it is suspended; resume or stop it with Tart")
        case .missing:
            return .unavailable("Tart no longer lists it")
        case .libraryUnavailable:
            return .unavailable("its Tart library is not available")
        case let .unknown(reason):
            return .unavailable(reason)
        }
    }

    /// A role takes a macOS seat and is started and stopped by Tartelet, so it must be a macOS VM Tartelet controls.
    static func requireRoleCapable(_ machine: ManualMachine, assumeMacOS: Bool) throws {
        let name = machine.id.name
        switch machine.ownership {
        case .external:
            throw SlotError(.notManaged, "\(name)'s own controller starts and stops it, so it cannot be a role. Add it as a launcher VM.")
        case .persistentCopy where !machine.isInSelectedLibrary:
            throw SlotError(.notManaged, "\(name) is not in the selected Tart library, so Tartelet cannot start it with capacity checks.")
        case .persistentCopy, .launcher:
            break
        }
        switch machine.spec?.os {
        case .macOS:
            return
        case .linux:
            throw SlotError(.notMacOS, "\(name) is a Linux VM; roles take macOS seats.")
        case .other, nil:
            guard assumeMacOS else {
                throw SlotError(.notMacOS, "Tartelet cannot tell \(name)'s system. If it is a macOS guest, add it with --macos.")
            }
        }
    }

    func assessment(of observation: SlotObservation) -> SlotAssessment? {
        guard let plan = observation.plan else {
            return nil
        }
        var assessment = SlotPlanner.assess(plan, observation.inventory, now: observation.now)
        if observation.isCarriedOut, assessment.state != .settled {
            let changes = assessment.steps.compactMap { step in step.vm.map { "\(step.action.rawValue) \($0)" } }
                + assessment.blocked.map(\.message)
            assessment.notes.append(
                "Generation \(plan.generation) settled and is not acted on again. Since then it would need: "
                    + changes.joined(separator: "; ") + ". Write the plan again to apply it."
            )
            assessment.state = .settled
            assessment.steps = []
            assessment.blocked = []
        }
        return assessment
    }

    func currentSplit(_ observation: SlotObservation) throws -> SlotSplit {
        guard let plan = observation.plan else {
            throw SlotError(.noPlan, "There is no plan yet. Write one with `tartelet slots set` or `tartelet slots use`.")
        }
        return plan.split
    }

    func validate(_ split: SlotSplit, _ observation: SlotObservation, ownPoolSeats: Int, checkOutside: Bool) throws {
        let roles = Set(observation.config.roles.map(\.name))
        if let unknown = split.vms.first(where: { !roles.contains($0) }) {
            throw SlotError(.notFound, "No role is named \(unknown). `tartelet slots roles` lists them.")
        }
        guard Set(split.vms).count == split.vms.count else {
            throw SlotError(.invalidSplit, "A VM is named twice; each role takes one seat.")
        }
        guard split.seats + ownPoolSeats <= seats else {
            let own = ownPoolSeats > 0 ? ", and Tartelet's own macOS runner pool holds \(ownPoolSeats)" : ""
            throw SlotError(.invalidSplit, "The split asks for \(split.seats) macOS seat(s); this Mac has \(seats)\(own).")
        }
        guard checkOutside, let outside = SlotPlanner.outsidePlan(observation.inventory, now: observation.now),
              outside > 0, split.seats + ownPoolSeats + outside > seats else {
            return
        }
        throw SlotError(
            .seatOutsidePlan,
            "\(outside) macOS guest(s) that are not the pool's, a role or Tartelet's own hold a seat this split needs. Stop them first."
        )
    }

    func write(_ observation: SlotObservation, split: SlotSplit, dryRun: Bool, checkOutside: Bool = true) throws -> SlotObservation {
        try validate(split, observation, ownPoolSeats: observation.inventory.ownPoolSeats, checkOutside: checkOutside)
        let generation = max(observation.plan?.generation ?? 0, observation.config.settledGeneration) + 1
        let plan = SlotPlan(generation: generation, split: split, updatedAt: now())
        if !dryRun {
            do {
                try store.savePlan(plan)
            } catch {
                throw SlotError(.planUnwritable, "The plan could not be written to \(store.directory) (\(error.localizedDescription)).")
            }
            planSaved()
        }
        var result = observation
        result.plan = plan
        result.dryRun = dryRun
        result.assessment = assessment(of: result)
        return result
    }

    func saveConfig(_ config: SlotsConfig, dryRun: Bool) throws {
        guard !dryRun else {
            return
        }
        do {
            try store.saveConfig(config)
        } catch {
            throw SlotError(.planUnwritable, "The roles and presets could not be written to \(store.directory) (\(error.localizedDescription)).")
        }
    }

    func carryOut() async {
        guard let observation = try? await observe(), let plan = observation.plan, !observation.isCarriedOut,
              let assessment = observation.assessment else {
            return
        }
        if assessment.state == .settled {
            var config = observation.config
            config.settledGeneration = plan.generation
            try? store.saveConfig(config)
            return
        }
        for step in assessment.steps where step.ready {
            // A newer plan saved during a long stop is carried out by the next pass, not by this one.
            guard (try? store.loadPlan())?.generation == plan.generation,
                  let name = step.vm, let id = observation.config.roles.first(where: { $0.name == name }) else {
                return
            }
            switch step.action {
            case .stop:
                await stop(id)
            case .start:
                await start(id)
                return
            case .waitPool:
                continue
            }
        }
    }

    func stop(_ id: ManualMachineID) async {
        do {
            if try await manualMachines.requestShutdown(id) == .stillRunning {
                record(.stop, id, .stopRefused, "\(id.name) was asked to stop but still runs; nothing was forced.")
            } else {
                failures[id.name] = nil
            }
        } catch {
            record(.stop, id, .stopRefused, "\(id.name)'s stop was refused: \(error.localizedDescription)")
        }
    }

    func start(_ id: ManualMachineID) async {
        do {
            try await manualMachines.start(id)
            failures[id.name] = nil
        } catch let refusal as CapacityRefusal {
            record(.start, id, .capacity, refusal.localizedDescription)
        } catch {
            record(.start, id, .startFailed, "\(id.name) did not start: \(error.localizedDescription)")
        }
    }

    func record(_ action: SlotFailure.Action, _ id: ManualMachineID, _ code: SlotBlock.Code, _ message: String) {
        let retryAt = now().addingTimeInterval(retryAfter)
        failures[id.name] = SlotFailure(
            action: action, code: code, message: message + " Retried at \(retryAt.formatted(.iso8601)).", retryAt: retryAt
        )
    }
}
