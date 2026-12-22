import Foundation

extension VMSizing.Planner {
    typealias Size = VMSizing.Size

    /// The proposal's roles, seats, presets, pools, limits, commands and notes, from the sizes already worked out.
    mutating func assemble(
        reading: VMSizing.HostReading, budget: VMSizing.Budget, demands: [VMSizing.Demand], dev: Size, devSystem: VMLayout.System,
        agent: VMLayout.System?
    ) -> VMSizing.Proposal {
        hostFigures()
        let mac = demands[0]
        let linux = demands[1]
        let limit = macSeats
        let devOnMac = devSystem == .mac
        let devHoldsSeatByDay = devOnMac && protectedDev == nil && devPlanned
        let seats = VMSizing.Seats(
            limit: limit, ciNight: min(mac.guests, limit), ciDay: devHoldsSeatByDay ? min(mac.guests, max(0, limit - 1)) : min(mac.guests, limit),
            devSystem: devSystem.rawValue
        )
        let existing = existingDevNames()
        let devName = devHoldsSeatByDay ? devMacName(existing) : nil
        let roles = rolePlans(demands: demands, dev: dev, devSystem: devSystem, agent: agent, existing: existing)
        let presets = presetPlans(seats: seats, devName: devName, protectedDev: devOnMac ? protectedDev?.name : nil)
        let limits = autotuneLimits(demands: demands, budget: budget, dev: dev)
        let proposedMemory = roles.reduce(0) { $0 + $1.count * $1.memoryGiB } + budget.fixedMemoryGiB
        notes(reading: reading, existing: existing, devName: devName, devOnMac: devHoldsSeatByDay, proposedMemory: proposedMemory, seats: seats)
        let commands = shortfall != nil ? [] : commandSteps(
            demands: demands, presets: presets, devName: devName, devExists: devOnMac && deviceExists(devName), limits: limits, reading: reading
        )
        return VMSizing.Proposal(
            dryRun: false, basis: demands.contains { $0.basis == "history" } ? "history" : "defaults", targetQueueP90Seconds: target,
            host: reading, budget: budget, shortfall: shortfall, hostStages: input.options.hostNeeds, roles: roles, seats: seats, presets: presets,
            pools: [poolPlan(mac, .mac), poolPlan(linux, .lnx)], autotune: limits, defaults: ledger.defaults, figures: ledger.figures,
            commands: commands, next: VMSizing.nextSteps, notes: ledger.notes, staleReferences: input.staleReferences
        )
    }

    private func deviceExists(_ name: String?) -> Bool {
        guard let name else {
            return false
        }
        return input.machines.contains { $0.name == name } || input.guests.contains { $0.name == name }
    }

    private func poolPlan(_ demand: VMSizing.Demand, _ system: VMLayout.System) -> VMSizing.PoolPlan {
        let pool = input.pools[system]
        return VMSizing.PoolPlan(
            pool: system == .mac ? "macOS" : "linux", count: demand.guests, currentCount: pool?.configured ?? 0, maximum: pool?.maximum ?? demand.cap,
            template: pool?.template, vcpus: demand.size.vcpus, memoryGiB: demand.size.memoryGiB, basis: demand.basis
        )
    }

    // MARK: Roles and seats

    private func devMacName(_ existing: [String]) -> String {
        if let named = input.machines.first(where: { machine in
            machine.isManaged && machine.guest == .darwin && VMLayout.parse(machine.name).map { $0.role == .dev && $0.copy == nil } == true
        }) {
            return named.name
        }
        if let running = input.guests.first(where: { isDevCandidate($0) && machine(of: $0) == nil && $0.guest == .darwin }) {
            return running.name
        }
        if let manual = input.machines.first(where: { $0.guest == .darwin && VMLayout.effectiveRole($0).map { $0.role == .dev && !$0.copy } == true }) {
            return manual.name
        }
        var taken = Set(input.machines.map(\.name) + input.guests.map(\.name) + existing)
        taken.formUnion(input.staleReferences.map(\.name))
        return VMLayout.nextName(role: .dev, system: .mac, taken: &taken)
    }

    private func rolePlans(
        demands: [VMSizing.Demand], dev: Size, devSystem: VMLayout.System, agent: VMLayout.System?, existing: [String]
    ) -> [VMSizing.RolePlan] {
        let devNote: String?
        if shortfall != nil {
            devNote = "Not proposed: there is too little \(shortfall?.resource ?? "memory") for a dev VM at its floor; see shortfall."
        } else if devSystem == .mac, !devPlanned, !devIsAccounted {
            devNote = Self.noSeatNote("the dev VM")
        } else if let protectedDev {
            let keeps = protectedDev.guest == .darwin ? "its size and its macOS seat" : "its size"
            devNote = "\(protectedDev.name) is protected: it keeps \(keeps) and no preset stops it."
        } else {
            devNote = existing.count > 1 ? "\(existing.count) guests are in use as dev VMs; the minimal layout has one." : nil
        }
        var roles = [
            VMSizing.RolePlan(
                role: "dev", system: devSystem.rawValue, count: shortfall == nil && devPlanned ? 1 : 0, vcpus: dev.vcpus, memoryGiB: dev.memoryGiB,
                existing: existing, note: devNote
            )
        ]
        for demand in demands where demand.guests > 0 {
            let templates = input.machines.filter(\.isManaged).compactMap { machine in
                VMLayout.parse(machine.name).flatMap { $0.role == .ci && $0.copy == nil && $0.system == demand.system ? machine.name : nil }
            }
            roles.append(VMSizing.RolePlan(
                role: "ci", system: demand.system.rawValue, count: demand.guests, vcpus: demand.size.vcpus,
                memoryGiB: demand.size.memoryGiB, existing: templates.sorted(), note: nil
            ))
        }
        if let agent {
            let names = input.machines.filter { $0.isManaged && VMLayout.parse($0.name)?.role == .agt }.map(\.name).sorted()
            let note: String? = if agentIsAccounted {
                "The agent VM is protected and runs, so its CPU, memory and seat are already held outside the proposal."
            } else if !agentPlanned, shortfall == nil {
                Self.noSeatNote("the agent VM")
            } else {
                nil
            }
            roles.append(VMSizing.RolePlan(
                role: "agt", system: agent.rawValue, count: shortfall == nil && agentPlanned ? 1 : 0, vcpus: VMSizing.agentSize.vcpus,
                memoryGiB: VMSizing.agentSize.memoryGiB, existing: names,
                note: note
            ))
        }
        return roles
    }

    /// Why a macOS guest that needs a seat is not proposed.
    static func noSeatNote(_ guest: String) -> String {
        "Not proposed: no macOS seat is left for \(guest). Apple allows two macOS guests at a time and the guests outside this proposal, "
            + "a dev or agent VM that already runs, or the other of the two VMs proposed for the seats hold them. Stop a guest that runs, "
            + "or give one of the two VMs up, then size again."
    }

    private func presetPlans(seats: VMSizing.Seats, devName: String?, protectedDev: String?) -> [VMSizing.PresetPlan] {
        guard seats.ciNight > 0 else {
            return []
        }
        guard let devName else {
            let when = protectedDev.map { "Always: \($0) is protected and keeps its macOS seat, so CI gets the rest." }
                ?? "Always: dev runs on Linux and takes no macOS seat, so CI keeps both."
            return [VMSizing.PresetPlan(name: VMSizing.ciPresetName, pool: seats.ciNight, vms: [], when: when)]
        }
        return [
            VMSizing.PresetPlan(
                name: VMSizing.dayPresetName, pool: seats.ciDay, vms: [devName],
                when: "While you work: the dev VM holds one macOS seat and CI gets \(seats.ciDay)."
            ),
            VMSizing.PresetPlan(
                name: VMSizing.nightPresetName, pool: seats.ciNight, vms: [],
                when: "Out of hours: CI takes both seats and the dev VM is stopped."
            )
        ]
    }

    // MARK: Autotune limits

    private func autotuneLimits(demands: [VMSizing.Demand], budget: VMSizing.Budget, dev: Size) -> VMSizing.Limits {
        let agentUse = agentReserve
        let floor = devPlanned ? devFloorForLimits(budget) : Size(vcpus: 0, memoryBytes: 0)
        let roomCPU = max(0, budget.vcpus - floor.vcpus - agentUse.vcpus)
        let roomMemory = max(0, budget.memoryGiB - floor.memoryGiB - agentUse.memoryGiB)
        let active = demands.filter { $0.guests > 0 }
        let total = max(active.reduce(0) { $0 + $1.guests }, 1)
        func countRange(_ demand: VMSizing.Demand, others: Size) -> String? {
            guard demand.guests > 0 else {
                return nil
            }
            let byCPU = max(0, roomCPU - others.vcpus) / max(demand.size.vcpus, 1)
            let byMemory = max(0, roomMemory - others.memoryGiB) / max(demand.size.memoryGiB, 1)
            return "1-\(max(demand.guests, min(demand.cap, byCPU, byMemory)))"
        }
        let macOthers = Size(vcpus: 0, memoryBytes: 0)
        let mac = demands[0]
        let linuxOthers = Size(vcpus: mac.guests * mac.size.vcpus, memoryBytes: UInt64(mac.guests * mac.size.memoryGiB) << 30)
        let sizes = active.isEmpty ? [VMSizing.defaultGuest] : active.map(\.size)
        let floors = (active.isEmpty ? [demands[0]] : active).map(\.floor)
        let cpuHigh = max(sizes.map(\.vcpus).max() ?? 0, min(VMSizing.guestCeiling.vcpus, roomCPU / total))
        let memoryHigh = max(sizes.map(\.memoryGiB).max() ?? 0, min(VMSizing.guestCeiling.memoryGiB, roomMemory / total))
        return VMSizing.Limits(
            macOSCount: countRange(mac, others: macOthers), linuxCount: countRange(demands[1], others: linuxOthers),
            vcpus: "\(floors.map(\.vcpus).min() ?? 2)-\(cpuHigh)", memoryGiB: "\(floors.map(\.memoryGiB).min() ?? 4)-\(memoryHigh)"
        )
    }

    private func devFloorForLimits(_ budget: VMSizing.Budget) -> Size {
        budget.vcpus >= 8 && budget.memoryGiB >= 32 ? VMSizing.devFloor : VMSizing.devFloorSmall
    }

    // MARK: Commands

    private func commandSteps(
        demands: [VMSizing.Demand], presets: [VMSizing.PresetPlan], devName: String?, devExists: Bool, limits: VMSizing.Limits,
        reading: VMSizing.HostReading
    ) -> [VMSizing.Step] {
        var steps: [VMSizing.Step] = []
        if let devName, devExists {
            steps.append(VMSizing.Step(
                command: "tartelet slots role add \(devName)", why: "Tag the dev VM as a role so a preset can give it a macOS seat; it starts and stops nothing."
            ))
        }
        for preset in presets {
            let vms = preset.vms.map { " --vm \($0)" }.joined()
            steps.append(VMSizing.Step(
                command: "tartelet slots preset save \(preset.name) --pool \(preset.pool)\(vms)", why: preset.when
            ))
        }
        var pairs: [String] = []
        for demand in demands where demand.enabled {
            let key = demand.system == .mac ? "macOS.count" : "linux.count"
            let current = input.pools[demand.system]?.configured ?? 0
            if demand.guests != current {
                pairs.append("\(key) \(demand.guests)")
            }
        }
        if !pairs.isEmpty {
            steps.append(VMSizing.Step(
                command: "tartelet settings set \(pairs.joined(separator: " "))",
                why: "Set the CI pool counts. The counts are the most each pool runs; auto-tuning stays inside the limits below."
            ))
        }
        var limitPairs: [String] = []
        if let value = limits.macOSCount {
            limitPairs.append("autotune.macOS.count \(value)")
        }
        if let value = limits.linuxCount {
            limitPairs.append("autotune.linux.count \(value)")
        }
        limitPairs.append("autotune.vcpus \(limits.vcpus)")
        limitPairs.append("autotune.memoryGiB \(limits.memoryGiB)")
        steps.append(VMSizing.Step(
            command: "tartelet settings set \(limitPairs.joined(separator: " "))",
            why: "Floors and ceilings that keep auto-tuning inside a range this Mac can carry. Auto-tuning stays off until `analytics autotune enable`."
        ))
        if reading.overCommitted, host.cpuOvercommit > 1, reading.guestVCPUs > host.cpus * host.cpuOvercommit - host.cpuReserve {
            steps.append(VMSizing.Step(
                command: "tartelet settings set cpuOvercommit 1", why: "Guests already promise more vCPUs than this Mac has; one vCPU per core stops the pile-up."
            ))
        }
        return steps
    }

    // MARK: History figures and notes

    private mutating func hostFigures() {
        guard let history = input.history else {
            ledger.note("There is no job history yet, so every figure here is a stated default (see defaults). Size again after a week of jobs.")
            return
        }
        ledger.figure("history window", "\(Int(history.windowDays.rounded())) days")
        if let idle = history.idleShare {
            ledger.figure("host idle share", "\(Int((idle * 100).rounded()))%")
        }
        if let utilization = history.meanUtilization {
            ledger.figure("host mean utilization", "\(Int(utilization.rounded()))%")
        }
        if !history.busiestHoursUTC.isEmpty {
            ledger.figure("busiest hours (UTC)", history.busiestHoursUTC.map(String.init).joined(separator: ", "))
        }
    }

    private mutating func notes(
        reading: VMSizing.HostReading, existing: [String], devName: String?, devOnMac: Bool, proposedMemory: Int, seats: VMSizing.Seats
    ) {
        if reading.overCommitted, shortfall == nil {
            ledger.note(
                "This Mac is over-committed (\(reading.reasons.joined(separator: "; "))), so the proposal sheds: its guests total \(proposedMemory) GiB, "
                    + "down from the \(reading.guestMemoryGiB) GiB running now. Nothing is stopped by this command."
            )
        }
        if reading.macOSGuests >= host.macOSGuestLimit {
            ledger.note(
                "Apple allows two macOS guests at a time and two macOS guests are running now, so a new one starts only after one stops; "
                    + "a preset changes who holds a seat as guests stop."
            )
        }
        if existing.count > 1 {
            ledger.note("\(existing.count) guests are in use as dev VMs (\(existing.joined(separator: ", "))); the minimal layout has one.")
        }
        if devOnMac, let devName, !input.machines.contains(where: { $0.name == devName }), !input.guests.contains(where: { $0.name == devName }) {
            ledger.note("No dev VM exists on macOS yet; create \(devName) first (`tartelet layout plan --dry-run` lists the steps), then tag it as a role.")
        }
        if devOnMac, seats.ciNight > seats.ciDay {
            ledger.note(
                "Dev on macOS holds a seat by day, so CI has \(seats.ciDay) by day and \(seats.ciNight) at night; the dev VM is stopped "
                    + "when the night preset applies."
            )
        }
    }
}
