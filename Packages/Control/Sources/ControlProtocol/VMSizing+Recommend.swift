import Foundation

public extension VMSizing {
    /// Probability that a job arriving at `servers` guests has to wait, for an offered load of arrival rate times mean job time.
    static func waitProbability(servers: Int, offeredLoad load: Double) -> Double {
        let count = max(servers, 1)
        guard load < Double(count) else {
            return 1
        }
        var term = 1.0
        var sum = 1.0
        for step in stride(from: 1, to: count, by: 1) {
            term *= load / Double(step)
            sum += term
        }
        let waiting = term * load / (Double(count) - load)
        return waiting / (sum + waiting)
    }

    /// The fewest guests whose 90th-percentile queue wait is within `targetSeconds` for this arrival rate and job time.
    static func serversNeeded(arrivalsPerHour: Double, meanJobSeconds: Double, targetSeconds: Double, maximum: Int = 64) -> Int {
        let job = max(meanJobSeconds, 1)
        let load = max(arrivalsPerHour, 0) * job / 3_600
        var servers = max(1, Int(load.rounded(.down)) + 1)
        while servers < maximum {
            let tail = waitProbability(servers: servers, offeredLoad: load) * exp(-(Double(servers) - load) * targetSeconds / job)
            if tail <= 0.1 {
                return servers
            }
            servers += 1
        }
        return maximum
    }

    /// The proposal for this Mac. It reads `input` and nothing else, so the same input gives the same proposal.
    static func recommend(_ input: Input) -> Proposal {
        var planner = Planner(input: input)
        return planner.proposal()
    }
}

extension VMSizing {
    /// One pool's CI guests as they are worked out: how many, how large, and what they must not shrink below.
    struct Demand {
        var system: VMLayout.System
        var enabled: Bool
        var guests: Int
        var wanted: Int
        var cap: Int
        var size: Size
        var floor: Size
        var basis: String
    }

    /// Which of the agent and dev VMs get a macOS seat, and how many seats CI has at night.
    struct SeatPlan {
        var agent = false
        var dev = false
        var ciSeats = 0
    }

    struct Planner {
        let input: Input
        var ledger = Ledger()
        let gib: UInt64 = 1 << 30
        /// The budget before it is held at zero: negative when the guests outside this proposal already hold more than the ceiling.
        var rawVCPUs = 0
        var rawMemoryGiB = 0
        var shortfall: Shortfall?

        init(input: Input) {
            self.input = input
        }

        var host: Host {
            input.host
        }

        var target: Int {
            input.options.targetQueueP90Seconds ?? VMSizing.targetQueueP90Seconds
        }

        /// The machine a running guest is, by its name or the guest name a launcher VM claims. A guest another tool or another Tart
        /// library runs is only ever a launcher VM; any other guest is a machine of the selected library. A machine of another
        /// library with the same name is neither, so it never stands for a managed VM and a managed VM never stands for it.
        func machine(of guest: Guest) -> VMLayout.Machine? {
            input.machines.first { machine in
                (machine.name == guest.name || machine.guestName == guest.name) && (guest.foreign ? machine.isLauncher : machine.isManaged)
            }
        }

        /// A guest the proposal does not size: another tool's or another library's, a protected VM, and a run or qa VM. Each keeps its
        /// CPU, memory and macOS seat, and none is the dev VM.
        func isFixed(_ guest: Guest) -> Bool {
            if guest.foreign || guest.isProtected {
                return true
            }
            guard let machine = machine(of: guest) else {
                return false
            }
            let role = VMLayout.effectiveRole(machine)?.role
            return machine.isProtected || role == .run || role == .qa
        }

        /// Not sized by the proposal and not the dev VM: `isFixed`, or a machine that plays another role than dev.
        func isDevCandidate(_ guest: Guest) -> Bool {
            guard !guest.managed, !isFixed(guest) else {
                return false
            }
            guard let machine = machine(of: guest) else {
                return true
            }
            return VMLayout.effectiveRole(machine)?.role == .dev
        }

        mutating func proposal() -> Proposal {
            if input.options.targetQueueP90Seconds == nil {
                ledger.usedDefault("targetQueueP90")
            }
            if let problem = input.inventoryProblem {
                ledger.note("The running guests could not be read (\(problem)), so none is counted and the proposal may be too large.")
            }
            let reading = hostReading()
            let budget = budget(reading)
            var demands = [poolDemand(.mac), poolDemand(.lnx)]
            let devSystem = devSystem()
            let agent = agentSystem()
            if let short = shortfall(demands) {
                shortfall = short
                ledger.note(short.why)
                for index in demands.indices {
                    demands[index].guests = 0
                }
                return assemble(
                    reading: reading, budget: budget, demands: demands, dev: Size(vcpus: 0, memoryBytes: 0), devSystem: devSystem, agent: agent
                )
            }
            let reserve = devReserve(budget)
            let agentUse = agentReserve
            let roomCPU = max(0, budget.vcpus - reserve.vcpus - agentUse.vcpus)
            let roomMemory = max(0, budget.memoryGiB - reserve.memoryGiB - agentUse.memoryGiB)
            fit(&demands, cpu: roomCPU, memoryGiB: roomMemory, reading: reading)
            let dev = devPlanned ? devSize(demands, budget: budget, reserve: reserve, agent: agentUse) : Size(vcpus: 0, memoryBytes: 0)
            return assemble(reading: reading, budget: budget, demands: demands, dev: dev, devSystem: devSystem, agent: agent)
        }

        // MARK: Host and budget

        private mutating func hostReading() -> HostReading {
            let guests = input.guests
            let guestMemory = guests.reduce(UInt64(0)) { $0 + $1.size.memoryBytes }
            let guestVCPUs = guests.reduce(0) { $0 + $1.size.vcpus }
            let macGuests = guests.filter { $0.guest == .darwin }.count
            let cpuBudget = max(0, host.cpus * max(host.cpuOvercommit, 1) - host.cpuReserve)
            var reasons: [String] = []
            if host.pressure != .normal {
                reasons.append("memory pressure is \(host.pressure.rawValue)")
            }
            if let swap = host.swapUsedBytes, swap > VMSizing.swapAllowanceBytes {
                reasons.append("swap in use is \(swap >> 30) GiB, above the \(VMSizing.swapAllowanceBytes >> 30) GiB allowance")
                ledger.usedDefault("swapAllowance")
            }
            if guestVCPUs > cpuBudget {
                reasons.append("guests hold \(guestVCPUs) vCPUs, over the \(cpuBudget) this Mac may promise")
            }
            if guestMemory > comfortCeiling {
                reasons.append("guests hold \(guestMemory >> 30) GiB, over the \(comfortCeiling >> 30) GiB comfort ceiling")
            }
            return HostReading(
                cpus: host.cpus, memoryGiB: Int(host.memoryBytes >> 30), macOSSeatLimit: host.macOSGuestLimit,
                cpuOvercommit: host.cpuOvercommit, memoryPressure: host.pressure.rawValue,
                swapUsedGiB: host.swapUsedBytes.map { Int($0 >> 30) }, guestVCPUs: guestVCPUs, guestMemoryGiB: Int(guestMemory >> 30),
                macOSGuests: macGuests, overCommitted: !reasons.isEmpty, reasons: reasons
            )
        }

        /// 70% of physical memory, and never more than physical memory less the host reserve.
        private var comfortCeiling: UInt64 {
            min(host.memoryBytes - min(host.memoryReserveBytes, host.memoryBytes), host.memoryBytes * UInt64(VMSizing.memoryComfortPercent) / 100)
        }

        private mutating func budget(_ reading: HostReading) -> Budget {
            ledger.usedDefault("memoryComfortShare")
            var ceiling = comfortCeiling
            let swapHigh = (host.swapUsedBytes ?? 0) > VMSizing.swapAllowanceBytes
            if host.pressure != .normal || swapHigh {
                let running = input.guests.reduce(UInt64(0)) { $0 + $1.size.memoryBytes }
                ceiling = (running > 0 ? min(ceiling, running) : ceiling) * UInt64(VMSizing.shedPercent) / 100
                ledger.usedDefault("shedShare")
            }
            let foreign = input.guests.filter(isFixed)
            let fixedCPU = foreign.reduce(0) { $0 + $1.size.vcpus }
            let fixedMemory = foreign.reduce(0) { $0 + Int(($1.size.memoryBytes + gib - 1) >> 30) }
            let kept = input.options.hostNeeds?.reserve
            if kept != nil {
                ledger.note(
                    "The host keeps \(kept?.cpus ?? 0) CPUs and \(kept?.memoryGiB ?? 0) GiB free for the stages that run on it, off the budget "
                        + "before any guest: \(kept?.reason ?? "")"
                )
            }
            let cpuTotal = max(0, host.cpus * max(host.cpuOvercommit, 1) - host.cpuReserve)
            let ceilingGiB = Int(ceiling >> 30)
            rawVCPUs = cpuTotal - fixedCPU - (kept?.cpus ?? 0)
            rawMemoryGiB = ceilingGiB - fixedMemory - (kept?.memoryGiB ?? 0)
            return Budget(
                vcpus: max(0, rawVCPUs), memoryGiB: max(0, rawMemoryGiB), memoryCeilingGiB: ceilingGiB,
                fixedVCPUs: fixedCPU, fixedMemoryGiB: fixedMemory, hostVCPUs: kept?.cpus ?? 0, hostMemoryGiB: kept?.memoryGiB ?? 0
            )
        }

        // MARK: Roles

        /// Machines that play the dev role by the layout's own rules, and running guests nothing else accounts for. A guest from a
        /// library Tartelet does not manage is neither: it is counted for seats and memory and never named as a role.
        func existingDevNames() -> [String] {
            let named = input.machines.filter { VMLayout.effectiveRole($0).map { $0.role == .dev && !$0.copy } == true }.map(\.name)
            let running = input.guests.filter { isDevCandidate($0) && machine(of: $0) == nil }.map(\.name)
            return Array(Set(named + running)).sorted()
        }

        /// The system of the dev VM that exists or runs; nil when there is none and the default applies.
        func resolvedDevSystem() -> VMLayout.System? {
            let dev = input.machines.first { VMLayout.effectiveRole($0).map { $0.role == .dev && !$0.copy } == true }
            if let system = dev?.guest.system {
                return system
            }
            return input.guests.filter(isDevCandidate).max { $0.size.memoryBytes < $1.size.memoryBytes }?.guest.system
        }

        private mutating func devSystem() -> VMLayout.System {
            if let system = resolvedDevSystem() {
                return system
            }
            ledger.usedDefault("devSystem")
            return .lnx
        }

        func agentSystem() -> VMLayout.System? {
            agentMachine.flatMap { VMLayout.parse($0.name)?.system }
        }

        private func devReserve(_ budget: Budget) -> Size {
            if !devPlanned {
                return Size(vcpus: 0, memoryBytes: 0)
            }
            return input.options.devShare.map { share in
                let percent = Int((share * 100).rounded())
                let floor = devFloorFor(budget)
                return Size(
                    vcpus: max(floor.vcpus, budget.vcpus * percent / 100), memoryBytes: UInt64(max(floor.memoryGiB, budget.memoryGiB * percent / 100)) << 30
                )
            } ?? devFloorFor(budget)
        }

        func devFloorFor(_ budget: Budget) -> Size {
            budget.vcpus >= 8 && budget.memoryGiB >= 32 ? VMSizing.devFloor : VMSizing.devFloorSmall
        }

        // MARK: CI pools

        private mutating func poolDemand(_ system: VMLayout.System) -> Demand {
            let pool = input.pools[system] ?? Pool(maximum: system == .mac ? host.macOSGuestLimit : VMSizing.linuxCountWithoutHistory)
            let title = system == .mac ? "macOS" : "Linux"
            let floor = VMSizing.guestFloor[system] ?? VMSizing.devFloorSmall
            let history = input.history?.pools[system]
            let enough = (history?.jobs ?? 0) >= VMSizing.minimumJobs
            if let history, !enough {
                ledger.note(
                    "\(title) has \(history.jobs) finished jobs in the window; a pool needs at least \(VMSizing.minimumJobs) to be sized from history."
                )
            }
            let enabled = system == .mac || pool.template != nil || pool.configured > 0 || enough
            if system == .mac, pool.template == nil, pool.configured == 0 {
                ledger.note(
                    "No macOS template is configured, so the macOS guests are sized from defaults; `tartelet layout plan --dry-run` lists the "
                        + "steps to make one."
                )
            }
            if !enabled {
                ledger.note(
                    "No Linux template is configured and no Linux job ran, so no Linux CI guests are proposed; add a ci-lnx template to use "
                        + "spare capacity."
                )
            }
            let cap = system == .mac ? min(pool.maximum, macSeats) : pool.maximum
            var demand = Demand(
                system: system, enabled: enabled, guests: 0, wanted: 0, cap: cap,
                size: pool.templateSize ?? VMSizing.defaultGuest, floor: floor, basis: "defaults"
            )
            guard enabled else {
                return demand
            }
            if let history, enough {
                demand.basis = "history"
                demand.size = sizeFromHistory(history, system: system, template: pool.templateSize, floor: floor)
                demand.wanted = countFromHistory(history, pool: pool, cap: cap, title: title)
            } else {
                if pool.templateSize == nil {
                    ledger.usedDefault(system == .mac ? "guestSize.macOS" : "guestSize.linux")
                }
                if system == .mac {
                    ledger.usedDefault("macOSCount")
                    demand.wanted = cap
                } else {
                    ledger.usedDefault("linuxCountCap")
                    demand.wanted = min(cap, VMSizing.linuxCountWithoutHistory)
                }
            }
            demand.guests = demand.wanted
            return demand
        }

        private mutating func sizeFromHistory(_ history: PoolHistory, system: VMLayout.System, template: Size?, floor: Size) -> Size {
            let base = template ?? history.jobSize ?? VMSizing.defaultGuest
            if template == nil, history.jobSize == nil, history.peakMemoryP90Bytes == nil || history.cpuP90Percent == nil {
                ledger.usedDefault(system == .mac ? "guestSize.macOS" : "guestSize.linux")
            }
            var size = base
            if let peak = history.peakMemoryP90Bytes {
                let needed = Int((peak * UInt64(VMSizing.sizingHeadroomPercent) / 100 + gib - 1) >> 30)
                size.memoryBytes = UInt64(min(max(needed, floor.memoryGiB), VMSizing.guestCeiling.memoryGiB)) << 30
            }
            if let cpu = history.cpuP90Percent {
                let needed = Int((cpu / 100 * Double(VMSizing.sizingHeadroomPercent) / 100).rounded(.up))
                size.vcpus = min(max(needed, floor.vcpus), VMSizing.guestCeiling.vcpus)
            }
            return size
        }

        private mutating func countFromHistory(_ history: PoolHistory, pool: Pool, cap: Int, title: String) -> Int {
            ledger.figure("\(title) jobs", "\(history.jobs)")
            if let wait = history.queueWaitP90Seconds {
                ledger.figure("\(title) queue wait p90", "\(Int(wait.rounded())) s")
            }
            let duration = history.meanDurationSeconds ?? Double(VMSizing.defaultMeanJobSeconds)
            if let mean = history.meanDurationSeconds {
                ledger.figure("\(title) mean job time", "\(Int(mean.rounded())) s")
            } else {
                ledger.usedDefault("meanJobTime")
            }
            let days = max(input.history?.windowDays ?? 1, 1)
            let arrivals = history.peakArrivalsPerHour ?? Double(history.jobs) / (days * 24)
            ledger.figure("\(title) peak arrivals per hour", String(format: "%.1f", arrivals))
            let needed = VMSizing.serversNeeded(arrivalsPerHour: arrivals, meanJobSeconds: duration, targetSeconds: Double(target))
            var count = needed
            let wait = history.queueWaitP90Seconds
            if let wait, wait > Double(target), needed <= pool.configured {
                count = pool.configured + 1
                ledger.note(
                    "\(title) queue wait p90 is \(Int(wait.rounded())) s, over the \(target) s target, though the model needs only \(needed); "
                        + "one guest is added."
                )
            } else if needed < pool.configured {
                // A guest is given back only while the wait is well under the target, and then one at a time.
                let slack = Double(target) * Double(VMSizing.queueSlackPercent) / 100
                count = (wait ?? .infinity) <= slack ? max(needed, pool.configured - 1) : pool.configured
            }
            if count > cap {
                ledger.note(
                    title == "macOS"
                        ? "macOS jobs need about \(count) guests to hold p90 under \(target) s, but a Mac runs \(host.macOSGuestLimit) macOS guests: "
                        + "no more macOS seat exists here. Move jobs that do not need macOS to Linux, or add a Mac."
                        : "Linux jobs need about \(count) guests to hold p90 under \(target) s, but the pool's maximum is \(cap)."
                )
            }
            return min(max(count, 1), cap)
        }

        /// Gives resources back in an order that protects the scarcest seats: Linux sizes, Linux count, macOS sizes, macOS count.
        private mutating func fit(_ demands: inout [Demand], cpu: Int, memoryGiB: Int, reading: HostReading) {
            func need(_ list: [Demand]) -> (cpu: Int, memory: Int) {
                list.reduce((0, 0)) { ($0.0 + $1.guests * $1.size.vcpus, $0.1 + $1.guests * $1.size.memoryGiB) }
            }
            let wanted = need(demands)
            let order: [(system: VMLayout.System, step: String)] = [
                (.lnx, "size"), (.lnx, "count"), (.mac, "size"), (.mac, "count"), (.lnx, "none"), (.mac, "none")
            ]
            var guardCount = 0
            while need(demands).cpu > cpu || need(demands).memory > memoryGiB, guardCount < 400 {
                guardCount += 1
                var changed = false
                for move in order where !changed {
                    guard let index = demands.firstIndex(where: { $0.system == move.system }), demands[index].guests > 0 else {
                        continue
                    }
                    switch move.step {
                    case "size":
                        let now = need(demands)
                        changed = shrink(&demands[index], cpuOver: now.cpu > cpu, memoryOver: now.memory > memoryGiB)
                    case "count":
                        if demands[index].guests > 1 {
                            demands[index].guests -= 1
                            changed = true
                        }
                    default:
                        demands[index].guests = 0
                        changed = true
                    }
                }
                if !changed {
                    break
                }
            }
            for demand in demands where demand.enabled && demand.guests < demand.wanted {
                let title = demand.system == .mac ? "macOS" : "Linux"
                ledger.note(
                    "\(title) CI gets \(demand.guests) of the \(demand.wanted) guests wanted: the budget has \(cpu) vCPUs and \(memoryGiB) "
                        + "GiB beside dev."
                )
            }
            let shortOnMemory = wanted.memory > memoryGiB
            if shortOnMemory, demands.contains(where: { $0.guests < $0.wanted }) {
                ledger.note(
                    "Memory is the binding limit: \(memoryGiB) GiB are left for CI beside dev once the guests outside this proposal and the "
                        + "memory ceiling are counted. More CPU would not add a guest."
                )
            }
            let shortOnCPU = wanted.cpu > cpu
            if shortOnCPU, demands.contains(where: { $0.guests < $0.wanted }) {
                let raised = host.cpus * (max(host.cpuOvercommit, 1) + 1) - host.cpuReserve
                ledger.note(
                    "CPU is the binding limit: \(reading.cpus) cores at an overcommit of \(host.cpuOvercommit) leave \(cpu) vCPUs for CI beside dev. "
                        + "`tartelet settings set cpuOvercommit \(host.cpuOvercommit + 1)` would allow \(raised) in all, at the price of slower guests when they all run flat out."
                )
            }
        }

        /// Takes a step off the resource that is over budget only: a CPU shortage never costs a guest its memory.
        private func shrink(_ demand: inout Demand, cpuOver: Bool, memoryOver: Bool) -> Bool {
            var next = demand.size
            if cpuOver {
                next.vcpus = max(demand.floor.vcpus, next.vcpus - 1)
            }
            if memoryOver {
                next.memoryBytes = UInt64(max(demand.floor.memoryGiB, next.memoryGiB - 2)) << 30
            }
            guard next != demand.size else {
                return false
            }
            demand.size = next
            return true
        }
    }
}

extension VMSizing.Planner {
    /// Nothing is proposed below a floor: when the budget cannot hold a dev VM at its floor beside one CI guest, it says which
    /// resource is short, by how much, and which guests would free it.
    func shortfall(_ demands: [VMSizing.Demand]) -> VMSizing.Shortfall? {
        let ci = demands.filter { $0.enabled && $0.cap > 0 }
        let agent = agentReserve
        let dev = devPlanned ? VMSizing.devFloorSmall : VMSizing.Size(vcpus: 0, memoryBytes: 0)
        let needMemory = dev.memoryGiB + agent.memoryGiB + (ci.map(\.floor.memoryGiB).min() ?? 0)
        let needCPU = dev.vcpus + agent.vcpus + (ci.map(\.floor.vcpus).min() ?? 0)
        guard needMemory > 0 || needCPU > 0 else {
            return nil
        }
        let memoryShort = rawMemoryGiB < needMemory
        guard memoryShort || rawVCPUs < needCPU else {
            return nil
        }
        let resource = memoryShort ? "memory" : "cpu"
        let unit = memoryShort ? "GiB" : "vCPUs"
        let needed = memoryShort ? needMemory : needCPU
        let available = memoryShort ? rawMemoryGiB : rawVCPUs
        let toFree = needed - available
        let stop = candidates(toFree: toFree, memory: memoryShort)
        let example = stop.isEmpty ? "" : " Stopping " + stop.map { "\($0.name) (\($0.amount) \(unit))" }.joined(separator: " and ") + " would do."
        let held = memoryShort ? "the guests outside this proposal and the memory ceiling leave \(max(0, available)) GiB" : "the CPU budget leaves \(max(0, available)) vCPUs"
        var floorOf = [devPlanned ? "a dev VM at its floor" : nil, agent.vcpus > 0 ? "the agent VM" : nil, ci.isEmpty ? nil : "one CI guest at its floor"]
            .compactMap { $0 }
        if floorOf.isEmpty {
            floorOf = ["the VMs proposed"]
        }
        let subject = floorOf.count > 1 ? floorOf.dropLast().joined(separator: ", ") + " and " + floorOf[floorOf.count - 1] : floorOf[0]
        let verb = floorOf.count > 1 || floorOf[0] == "the VMs proposed" ? "need" : "needs"
        let why = "\(memoryShort ? "Memory" : "CPU") is the limit: \(held), and \(subject) \(verb) "
            + "\(needed) \(unit). No VM is proposed below a floor. Free at least \(toFree) \(unit), then size again.\(example)"
        return VMSizing.Shortfall(resource: resource, unit: unit, needed: needed, available: available, toFree: toFree, stop: stop, why: why)
    }

    /// The smallest single running guest that frees enough, else the largest ones until they do. A protected, run or qa VM is never one.
    private func candidates(toFree: Int, memory: Bool) -> [VMSizing.Candidate] {
        // "Stopping <name>" is only a name, so a guest that shares the name of a protected VM, a run VM someone relies on or a qa VM
        // an agent may hold is never offered, whichever library it is in and whether or not that VM runs.
        let kept = Set(input.machines.filter { machine in
            let role = VMLayout.effectiveRole(machine)?.role
            return machine.isProtected || role == .run || role == .qa
        }.flatMap { [$0.name, $0.guestName ?? $0.name] })
        // Only a guest the proposal leaves alone frees anything when stopped.
        let stoppable = input.guests.filter { isFixed($0) && !$0.isProtected && !kept.contains($0.name) }
        let sized = stoppable.map { guest in
            VMSizing.Candidate(name: guest.name, amount: memory ? guest.size.memoryGiB : guest.size.vcpus)
        }.sorted { $0.amount < $1.amount }
        if let one = sized.first(where: { $0.amount >= toFree }) {
            return [one]
        }
        var picked: [VMSizing.Candidate] = []
        var freed = 0
        for candidate in sized.reversed() where freed < toFree && picked.count < 3 {
            picked.append(candidate)
            freed += candidate.amount
        }
        return freed >= toFree ? picked : []
    }
}

extension VMSizing.Planner {
    /// A running guest `isFixed` already holds its CPU, memory and macOS seat in the budget, so nothing more is reserved for it.
    func isAccounted(_ machine: VMLayout.Machine) -> Bool {
        input.guests.contains { isFixed($0) && self.machine(of: $0)?.name == machine.name }
    }

    /// A protected dev VM keeps its size and its seat and is never stopped: it is not sized, not tagged as a role and in no preset.
    var protectedDev: VMLayout.Machine? {
        input.machines.first { $0.isProtected && VMLayout.effectiveRole($0).map { $0.role == .dev && !$0.copy } == true }
    }

    var devIsAccounted: Bool {
        protectedDev.map(isAccounted) ?? false
    }

    /// The agent VM in the selected library: a machine in another library is counted, never planned, whatever its name.
    private var agentMachine: VMLayout.Machine? {
        input.machines.first { $0.isManaged && VMLayout.parse($0.name).map { $0.role == .agt && $0.copy == nil } == true }
    }

    var agentRunsNow: Bool {
        agentMachine.map { agent in input.guests.contains { machine(of: $0)?.name == agent.name } } ?? false
    }

    /// A dev VM is sized unless a protected one already runs, or it is on macOS and no seat is left for it.
    var devPlanned: Bool {
        !devIsAccounted && (resolvedDevSystem() != .mac || seatPlan.dev)
    }

    /// An agent VM is proposed when one exists, a protected one does not already run, and on macOS a seat is left for it.
    var agentPlanned: Bool {
        agentMachine != nil && !agentIsAccounted && (agentSystem() != .mac || seatPlan.agent)
    }

    var agentIsAccounted: Bool {
        agentMachine.map(isAccounted) ?? false
    }

    /// What the agent VM takes from the budget: nothing unless it is proposed.
    var agentReserve: VMSizing.Size {
        agentPlanned ? VMSizing.agentSize : VMSizing.Size(vcpus: 0, memoryBytes: 0)
    }

    mutating func devSize(_ demands: [VMSizing.Demand], budget: VMSizing.Budget, reserve: VMSizing.Size, agent: VMSizing.Size) -> VMSizing.Size {
        let ciCPU = demands.reduce(0) { $0 + $1.guests * $1.size.vcpus }
        let ciMemory = demands.reduce(0) { $0 + $1.guests * $1.size.memoryGiB }
        let leftCPU = max(0, budget.vcpus - ciCPU - agent.vcpus)
        let leftMemory = max(0, budget.memoryGiB - ciMemory - agent.memoryGiB)
        if let share = input.options.devShare {
            ledger.usedDefault("devShare", value: "\(Int((share * 100).rounded()))% of the usable CPU and memory")
            return VMSizing.Size(vcpus: min(reserve.vcpus, leftCPU), memoryBytes: UInt64(min(reserve.memoryGiB, leftMemory)) << 30)
        }
        let percent = devCapPercent(demands)
        let floor = devFloorFor(budget)
        let capCPU = max(floor.vcpus, budget.vcpus * percent / 100)
        let capMemory = max(floor.memoryGiB, budget.memoryGiB * percent / 100)
        ledger.usedDefault("devFloor", value: "\(floor.vcpus) vCPUs, \(floor.memoryGiB) GiB")
        let vcpus = min(leftCPU, capCPU, VMSizing.devCeiling.vcpus)
        let memory = min(leftMemory, capMemory, VMSizing.devCeiling.memoryGiB)
        return VMSizing.Size(vcpus: vcpus, memoryBytes: UInt64(memory) << 30)
    }

    mutating func devCapPercent(_ demands: [VMSizing.Demand]) -> Int {
        let measured = input.history?.pools.filter { $0.value.jobs >= VMSizing.minimumJobs } ?? [:]
        let queued = measured.values.contains { ($0.queueWaitP90Seconds ?? 0) > Double(target) }
        if queued {
            ledger.usedDefault(
                "devShareCap", value: "\(VMSizing.devSharePercentCapWhenQueued)% of the usable CPU and memory",
                reason: "A pool's queue wait is over its target, so dev gives CI more: its cap drops from \(VMSizing.devSharePercentCap)%."
            )
            return VMSizing.devSharePercentCapWhenQueued
        }
        if let idle = input.history?.idleShare, !measured.isEmpty, idle * 100 >= Double(VMSizing.idleSharePercentForLargerDev) {
            ledger.usedDefault(
                "devShareCap", value: "\(VMSizing.devSharePercentCapWhenIdle)% of the usable CPU and memory",
                reason: "The Mac was idle \(Int((idle * 100).rounded()))% of the time and every queue stayed within its target, "
                    + "so dev may take more: the cap rises from \(VMSizing.devSharePercentCap)%."
            )
            return VMSizing.devSharePercentCapWhenIdle
        }
        ledger.usedDefault("devShareCap")
        return VMSizing.devSharePercentCap
    }
}

extension VMSizing.Planner {
    /// macOS seats CI and dev can share: what `seatPlan` leaves CI at night.
    var macSeats: Int {
        seatPlan.ciSeats
    }

    /// Who gets the macOS seats the fixed guests leave: a dev or agent VM that runs now keeps the seat it holds, then the agent
    /// VM, then the dev VM. One that gets no seat is not proposed, since a third macOS guest would not start.
    var seatPlan: VMSizing.SeatPlan {
        var free = max(0, host.macOSGuestLimit - input.guests.filter { isFixed($0) && $0.guest == .darwin }.count)
        let wantsAgent = agentSystem() == .mac && !agentIsAccounted
        let wantsDev = resolvedDevSystem() == .mac && !devIsAccounted
        var plan = VMSizing.SeatPlan()
        for agent in devRunsNow && !agentRunsNow ? [false, true] : [true, false] where free > 0 && (agent ? wantsAgent : wantsDev) {
            free -= 1
            if agent {
                plan.agent = true
            } else {
                plan.dev = true
            }
        }
        // An unprotected dev VM holds its seat by day only: the night preset stops it and CI takes the seat.
        plan.ciSeats = free + (plan.dev && protectedDev == nil ? 1 : 0)
        return plan
    }

    /// An unprotected macOS dev guest runs now and so already holds a seat.
    private var devRunsNow: Bool {
        input.guests.contains { $0.guest == .darwin && isDevCandidate($0) }
    }
}
