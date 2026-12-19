import Foundation

/// Keeps the slot plan and carries it out. It starts and stops only VMs tagged as roles, through the same calls as the
/// Settings window, so the same capacity check and the same refusals apply, and it never forces a stop.
@MainActor
public final class SlotController {
    public static let reservedNames: Set<String> = ["pool", "off"]
    /// How long to wait after an unexpected stop, and between restart attempts.
    public static let restartBackoff: TimeInterval = 60
    /// How many times a role is started again after unexpected stops before `slots` reports it blocked.
    public static let restartLimit = 3
    /// How long a restarted role must stay running before a later stop counts as a first one again. A role that stops
    /// sooner keeps the attempts it already used, so a guest that boots and crashes cannot be restarted forever.
    public static let restartStableWindow: TimeInterval = 600

    let store: SlotStore
    let manualMachines: ManualMachines
    private let macOSGuests: @MainActor () async -> Int?
    private let ownPoolSeats: @MainActor () -> Int
    let now: @MainActor () -> Date
    private let planSaved: @MainActor () -> Void
    let seats: Int
    let retryAfter: TimeInterval
    let restartBackoff: TimeInterval
    let restartLimit: Int
    let restartStableWindow: TimeInterval
    public var onRestart: (@MainActor (SlotRestartAttempt) -> Void)?
    var failures: [String: SlotFailure] = [:]
    var failuresGeneration = 0
    var lastRoleStates: [String: SlotRoleState] = [:]
    var requestedStops: Set<String> = []
    var restarts: [String: SlotRestartState] = [:]
    var restartStreaks: [String: SlotRestartStreak] = [:]
    var sawRoleStates = false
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
        retryAfter: TimeInterval = 60,
        restartBackoff: TimeInterval = 60,
        restartLimit: Int = 3,
        restartStableWindow: TimeInterval? = nil,
        onRestart: (@MainActor (SlotRestartAttempt) -> Void)? = nil
    ) {
        self.store = store
        self.manualMachines = manualMachines
        self.macOSGuests = macOSGuests
        self.ownPoolSeats = ownPoolSeats
        self.now = now
        self.planSaved = planSaved
        self.seats = seats
        self.retryAfter = retryAfter
        self.restartBackoff = restartBackoff
        self.restartLimit = restartLimit
        self.restartStableWindow = restartStableWindow ?? Self.restartStableWindow
        self.onRestart = onRestart
        manualMachines.onShutdownRequested = { [weak self] id in
            self?.noteStopRequested(id.name)
        }
        manualMachines.onShutdownRefused = { [weak self] id in
            self?.noteStopRefused(id.name)
        }
    }

    /// The plan in force, without refreshing VMs. Nil when no plan has been saved.
    public func currentPlan() throws -> SlotPlan? {
        do {
            return try store.loadPlan()
        } catch {
            throw SlotError(.storeUnreadable, "The slot files in \(store.directory) cannot be read (\(error.localizedDescription)). Nothing was changed.")
        }
    }

    /// The plan generation and the generation already carried out, without refreshing VMs.
    public func planRevisions() throws -> (generation: Int?, settledGeneration: Int) {
        do {
            return (try store.loadPlan()?.generation, try store.loadConfig().settledGeneration)
        } catch {
            throw SlotError(.storeUnreadable, "The slot files in \(store.directory) cannot be read (\(error.localizedDescription)). Nothing was changed.")
        }
    }

    /// Role VMs tagged in the slots file. Reads the file only; it does not refresh the manual list.
    public func taggedRoles() throws -> [ManualMachineID] {
        do {
            return try store.loadConfig().roles
        } catch {
            throw SlotError(.storeUnreadable, "The slot files in \(store.directory) cannot be read (\(error.localizedDescription)). Nothing was changed.")
        }
    }

    public func observe() async throws -> SlotObservation {
        try await observe(refreshing: true)
    }

    /// Judges the current plan from the slot files and the VM list as last read. Does not refresh Tart or persist discoveries.
    public func peek() async throws -> SlotObservation {
        try await observe(refreshing: false)
    }

    func observe(refreshing: Bool) async throws -> SlotObservation {
        let config: SlotsConfig
        let plan: SlotPlan?
        do {
            config = try store.loadConfig()
            plan = try store.loadPlan()
        } catch {
            throw SlotError(.storeUnreadable, "The slot files in \(store.directory) cannot be read (\(error.localizedDescription)). Nothing was changed.")
        }
        if refreshing {
            await manualMachines.refresh()
        }
        let host = await macOSGuests()
        // Only a newer generation clears them: a read that began under an older plan can finish after a newer one.
        if let plan, plan.generation > failuresGeneration {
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
        observation.hidden = manualMachines.hiddenByLauncher
        noteRoleStates(observation)
        observation.restarts = restarts
        observation.assessment = assessment(of: observation)
        return observation
    }

    /// Saves `split` as the next generation, or with `dryRun` only judges it. A newer write replaces a pending one.
    /// `ifGeneration` refuses the write unless the plan in force is still that generation.
    public func apply(_ split: SlotSplit, dryRun: Bool, ifGeneration: Int? = nil) async throws -> SlotObservation {
        let observation = try await observe()
        try requireGeneration(ifGeneration)
        return try write(observation, split: split, dryRun: dryRun, ifGeneration: ifGeneration)
    }

    /// Moves one seat from `from` to `to`: `pool`, `off` or a role.
    public func move(from: String, to: String, dryRun: Bool, ifGeneration: Int? = nil) async throws -> SlotObservation {
        let observation = try await observe()
        try requireGeneration(ifGeneration)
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
        return try write(observation, split: split, dryRun: dryRun, relative: true, ifGeneration: ifGeneration)
    }

    /// Lowers the pool's seats by `count`, all of them when nil, to off. Running jobs finish; nothing new starts.
    public func drain(_ count: Int?, dryRun: Bool, ifGeneration: Int? = nil) async throws -> SlotObservation {
        let observation = try await observe()
        try requireGeneration(ifGeneration)
        var split = try currentSplit(observation)
        let count = count ?? split.pool
        guard count <= split.pool else {
            throw SlotError(.invalidSplit, "The plan gives the pool \(split.pool) seat(s), so \(count) cannot be drained.")
        }
        split.pool -= count
        return try write(observation, split: split, dryRun: dryRun, relative: true, ifGeneration: ifGeneration)
    }

    public func use(preset name: String, dryRun: Bool, ifGeneration: Int? = nil) async throws -> SlotObservation {
        let observation = try await observe()
        try requireGeneration(ifGeneration)
        guard let preset = observation.config.presets.first(where: { $0.name == name }) else {
            throw SlotError(.notFound, "No preset is named \(name). `tartelet slots preset list` lists them.")
        }
        return try write(observation, split: preset.split, dryRun: dryRun, ifGeneration: ifGeneration)
    }

    /// Withdraws a pending switch: the plan becomes what runs now, as a new generation. A VM already asked to shut down
    /// is left out, because the request cannot be taken back. Nothing is written when the plan has settled.
    public func cancel(dryRun: Bool, ifGeneration: Int? = nil) async throws -> SlotObservation {
        let observation = try await observe()
        try requireGeneration(ifGeneration)
        guard let plan = observation.plan else {
            throw SlotError(.noPlan, "There is no plan to cancel.")
        }
        guard !observation.isCarriedOut, observation.assessment?.state != .settled else {
            return observation
        }
        let vms = observation.inventory.roles.filter { $0.state == .running || $0.state == .starting }.map(\.name)
        let room = max(0, seats - observation.inventory.ownPoolSeats - vms.count)
        let pool = observation.assessment?.poolGuests ?? plan.externalPool.macOS
        return try write(
            observation, split: SlotSplit(pool: min(pool, room), vms: vms), dryRun: dryRun, checkOutside: false, relative: true,
            ifGeneration: ifGeneration
        )
    }

    public func addRole(_ name: String, assumeMacOS: Bool, dryRun: Bool, ifGeneration: Int? = nil) async throws -> SlotObservation {
        var observation = try await observe()
        try requireGeneration(ifGeneration)
        guard !Self.reservedNames.contains(name) else {
            throw SlotError(.reservedName, "\(name) names the pool or an unused seat, so it cannot be a role.")
        }
        let matches = manualMachines.machines.filter { $0.id.name == name }
        // An external VM and a persistent copy can share a name; the one Tartelet can start is the role.
        let managed = matches.filter { $0.ownership != .external }
        guard let machine = managed.count == 1 ? managed.first : matches.count == 1 ? matches.first : nil else {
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
        observation.config = try updateConfig(dryRun: dryRun) { config in
            // Roles are told apart by name, so a second VM of the same name in another library cannot be one.
            if config.roles.contains(where: { $0.name == name && $0 != machine.id }) {
                throw SlotError(.ambiguous, "A role named \(name) already exists for a VM in another library. Remove that role first.")
            }
            if !config.roles.contains(machine.id) {
                config.roles.append(machine.id)
            }
        }
        // The reply shows every role as it runs now: the roles read before this add, or saved by a write that overlapped
        // it, did not all make it into the inventory.
        for id in observation.config.roles where !observation.inventory.roles.contains(where: { $0.name == id.name }) {
            let role = manualMachines.machine(id)
            observation.machines[id.name] = role
            observation.inventory.roles.append(SlotRoleObservation(name: id.name, state: Self.state(role)))
        }
        observation.dryRun = dryRun
        return observation
    }

    public func removeRole(_ name: String, dryRun: Bool, ifGeneration: Int? = nil) async throws -> SlotObservation {
        var observation = try await observe()
        try requireGeneration(ifGeneration)
        guard observation.config.roles.contains(where: { $0.name == name }) else {
            throw SlotError(.notFound, "No role is named \(name). `tartelet slots roles` lists them.")
        }
        observation.config = try updateConfig(dryRun: dryRun) { config in
            let plan: SlotPlan?
            do {
                plan = try store.loadPlan()
            } catch {
                throw SlotError(.storeUnreadable, "The plan in \(store.directory) cannot be read, so no role was removed.")
            }
            if plan?.vms.contains(name) == true {
                throw SlotError(.roleInUse, "The plan gives \(name) a seat. Switch it off first, for example `tartelet slots switch \(name) pool`.")
            }
            config.roles.removeAll { $0.name == name }
            config.restart.removeAll { $0 == name }
        }
        observation.machines[name] = nil
        forgetRestarts(name)
        lastRoleStates[name] = nil
        requestedStops.remove(name)
        observation.dryRun = dryRun
        return observation
    }

    /// Turns restarting after an unexpected stop on or off for one role. Off by default.
    public func setRestart(
        _ name: String, enabled: Bool, dryRun: Bool, ifGeneration: Int? = nil
    ) async throws -> SlotObservation {
        var observation = try await observe()
        try requireGeneration(ifGeneration)
        guard observation.config.roles.contains(where: { $0.name == name }) else {
            throw SlotError(.notFound, "No role is named \(name). `tartelet slots roles` lists them.")
        }
        observation.config = try updateConfig(dryRun: dryRun) { config in
            if enabled {
                if !config.restart.contains(name) {
                    config.restart.append(name)
                }
            } else {
                config.restart.removeAll { $0 == name }
            }
        }
        if !dryRun, !enabled {
            forgetRestarts(name)
        }
        observation.restarts = restarts
        observation.dryRun = dryRun
        observation.assessment = assessment(of: observation)
        return observation
    }

    /// Saves `split` under `name`, or the current plan when `split` is nil. A preset of that name is replaced.
    public func savePreset(_ name: String, split: SlotSplit?, dryRun: Bool, ifGeneration: Int? = nil) async throws -> SlotObservation {
        var observation = try await observe()
        try requireGeneration(ifGeneration)
        if let problem = ManualMachineName.problem(name, existing: [], reserved: []) {
            throw SlotError(.invalidName, problem)
        }
        let split = try split ?? currentSplit(observation)
        try validate(split, observation, ownPoolSeats: 0, checkOutside: false)
        observation.config = try updateConfig(dryRun: dryRun) { config in
            config.presets.removeAll { $0.name == name }
            config.presets.append(SlotPreset(name: name, split: split))
        }
        observation.dryRun = dryRun
        return observation
    }

    public func removePreset(_ name: String, dryRun: Bool, ifGeneration: Int? = nil) async throws -> SlotObservation {
        var observation = try await observe()
        try requireGeneration(ifGeneration)
        guard observation.config.presets.contains(where: { $0.name == name }) else {
            throw SlotError(.notFound, "No preset is named \(name). `tartelet slots preset list` lists them.")
        }
        observation.config = try updateConfig(dryRun: dryRun) { $0.presets.removeAll { $0.name == name } }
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
            await restartUnexpectedStops()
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
        // A role with a restart pending is reported through that restart, so only the other roles' changes are drift.
        let restarting = Set(restarts.keys).intersection(plan.vms)
        if observation.isCarriedOut, !restarting.isEmpty || assessment.state != .settled {
            let steps = assessment.steps.filter { !restarting.contains($0.vm ?? "") }
            let blocked = assessment.blocked.filter { !restarting.contains($0.vm ?? "") }
            let changes = steps.compactMap { step in step.vm.map { "\(step.action.rawValue) \($0)" } } + blocked.map(\.message)
            if !changes.isEmpty {
                assessment.notes.append(
                    "Generation \(plan.generation) settled and is not acted on again. Since then it would need: "
                        + changes.joined(separator: "; ") + ". Write the plan again to apply it."
                )
            }
            assessment.state = .settled
            assessment.steps = []
            assessment.blocked = []
        }
        return overlayRestarts(assessment, observation)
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

    /// The generation comes from the folder as it is now, read with no suspension before the save, so two writes that
    /// overlap never share one. A `relative` write, derived from the plan it read, is refused when the plan changed since.
    /// `ifGeneration` refuses the write unless that stored generation is still the one the caller last read.
    func write(
        _ observation: SlotObservation, split: SlotSplit, dryRun: Bool, checkOutside: Bool = true, relative: Bool = false,
        ifGeneration: Int? = nil
    ) throws -> SlotObservation {
        try validate(split, observation, ownPoolSeats: observation.inventory.ownPoolSeats, checkOutside: checkOutside)
        let stored: SlotPlan?
        let config: SlotsConfig
        do {
            stored = try store.loadPlan()
            config = try store.loadConfig()
        } catch {
            throw SlotError(.storeUnreadable, "The slot files in \(store.directory) cannot be read (\(error.localizedDescription)). Nothing was changed.")
        }
        try requireGeneration(ifGeneration, current: stored?.generation ?? 0)
        if relative, let current = stored?.generation, current != observation.plan?.generation {
            throw SlotError(.planChanged, "Another write saved generation \(current) while this one was prepared. Nothing was changed; run it again.")
        }
        // A role removed while this write read the host is not given a seat.
        if let gone = split.vms.first(where: { name in !config.roles.contains { $0.name == name } }) {
            throw SlotError(.notFound, "No role is named \(gone). `tartelet slots roles` lists them.")
        }
        let generation = max(stored?.generation ?? 0, config.settledGeneration) + 1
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

    /// The plan generation in force: `plan.json`'s generation, or 0 when there is no plan yet.
    func currentGeneration() throws -> Int {
        do {
            return try store.loadPlan()?.generation ?? 0
        } catch {
            throw SlotError(
                .storeUnreadable,
                "The slot files in \(store.directory) cannot be read (\(error.localizedDescription)). Nothing was changed."
            )
        }
    }

    func requireGeneration(_ expected: Int?, current stored: Int? = nil) throws {
        guard let expected else {
            return
        }
        let current = try stored ?? currentGeneration()
        guard current == expected else {
            throw SlotError(
                .generationConflict,
                "The plan is generation \(current), not \(expected). Nothing was changed; re-read `tartelet slots` and decide again.",
                generation: current
            )
        }
    }
}
