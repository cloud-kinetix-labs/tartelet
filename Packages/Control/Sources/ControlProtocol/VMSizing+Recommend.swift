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

    struct Planner {
        let input: Input
        var ledger = Ledger()
        let gib: UInt64 = 1 << 30

        init(input: Input) {
            self.input = input
        }

        var host: Host {
            input.host
        }

        var target: Int {
            input.options.targetQueueP90Seconds ?? VMSizing.targetQueueP90Seconds
        }

        /// macOS seats CI and dev can share: Apple's limit less the macOS guests another tool runs, which keep theirs.
        var macSeats: Int {
            max(0, host.macOSGuestLimit - input.guests.filter { $0.foreign && $0.guest == .darwin }.count)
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
            let reserve = devReserve(budget)
            let agentUse = agent == nil ? Size(vcpus: 0, memoryBytes: 0) : VMSizing.agentSize
            let roomCPU = max(0, budget.vcpus - reserve.vcpus - agentUse.vcpus)
            let roomMemory = max(0, budget.memoryGiB - reserve.memoryGiB - agentUse.memoryGiB)
            fit(&demands, cpu: roomCPU, memoryGiB: roomMemory, reading: reading)
            let dev = devSize(demands, budget: budget, reserve: reserve, agent: agentUse)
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
            let foreign = input.guests.filter(\.foreign)
            let fixedCPU = foreign.reduce(0) { $0 + $1.size.vcpus }
            let fixedMemory = foreign.reduce(0) { $0 + Int(($1.size.memoryBytes + gib - 1) >> 30) }
            let cpuTotal = max(0, host.cpus * max(host.cpuOvercommit, 1) - host.cpuReserve)
            let ceilingGiB = Int(ceiling >> 30)
            return Budget(
                vcpus: max(0, cpuTotal - fixedCPU), memoryGiB: max(0, ceilingGiB - fixedMemory), memoryCeilingGiB: ceilingGiB,
                fixedVCPUs: fixedCPU, fixedMemoryGiB: fixedMemory
            )
        }

        // MARK: Roles

        func existingDevNames() -> [String] {
            let named = input.machines.compactMap { machine in VMLayout.parse(machine.name).flatMap { $0.role == .dev ? machine.name : nil } }
            let running = input.guests.filter { !$0.managed && !$0.foreign }.map(\.name)
            return Array(Set(named + running)).sorted()
        }

        private mutating func devSystem() -> VMLayout.System {
            let conforming = input.machines.compactMap { VMLayout.parse($0.name) }.first { $0.role == .dev && $0.copy == nil }
            if let conforming {
                return conforming.system
            }
            let running = input.guests.filter { !$0.managed && !$0.foreign }.max { $0.size.memoryBytes < $1.size.memoryBytes }
            if let system = running?.guest.system {
                return system
            }
            ledger.usedDefault("devSystem")
            return .lnx
        }

        func agentSystem() -> VMLayout.System? {
            input.machines.compactMap { VMLayout.parse($0.name) }.first { $0.role == .agt && $0.copy == nil }?.system
        }

        private func devReserve(_ budget: Budget) -> Size {
            input.options.devShare.map { share in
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
                demand.size = sizeFromHistory(history, template: pool.templateSize, floor: floor)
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

        private mutating func sizeFromHistory(_ history: PoolHistory, template: Size?, floor: Size) -> Size {
            let base = template ?? history.jobSize ?? VMSizing.defaultGuest
            var size = base
            if let peak = history.peakMemoryP90Bytes {
                let needed = Int((peak * UInt64(VMSizing.sizingHeadroomPercent) / 100 + gib - 1) >> 30)
                size.memoryBytes = UInt64(min(max(needed, floor.memoryGiB), VMSizing.guestCeiling.memoryGiB)) << 30
            } else if template == nil {
                ledger.usedDefault("guestSize.macOS")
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
            if let wait = history.queueWaitP90Seconds {
                if wait > Double(target), needed <= pool.configured {
                    count = pool.configured + 1
                    ledger.note(
                        "\(title) queue wait p90 is \(Int(wait.rounded())) s, over the \(target) s target, though the model needs only \(needed); "
                            + "one guest is added."
                    )
                } else if wait <= Double(target) * Double(VMSizing.queueSlackPercent) / 100, needed < pool.configured {
                    count = max(needed, pool.configured - 1)
                }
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

        // MARK: Dev

        private mutating func devSize(_ demands: [Demand], budget: Budget, reserve: Size, agent: Size) -> Size {
            let ciCPU = demands.reduce(0) { $0 + $1.guests * $1.size.vcpus }
            let ciMemory = demands.reduce(0) { $0 + $1.guests * $1.size.memoryGiB }
            let leftCPU = max(0, budget.vcpus - ciCPU - agent.vcpus)
            let leftMemory = max(0, budget.memoryGiB - ciMemory - agent.memoryGiB)
            if let share = input.options.devShare {
                ledger.usedDefault("devShare", value: "\(Int((share * 100).rounded()))% of the usable CPU and memory")
                return Size(vcpus: min(reserve.vcpus, leftCPU), memoryBytes: UInt64(min(reserve.memoryGiB, leftMemory)) << 30)
            }
            let percent = devCapPercent(demands)
            let floor = devFloorFor(budget)
            let capCPU = max(floor.vcpus, budget.vcpus * percent / 100)
            let capMemory = max(floor.memoryGiB, budget.memoryGiB * percent / 100)
            ledger.usedDefault("devFloor", value: "\(floor.vcpus) vCPUs, \(floor.memoryGiB) GiB")
            let vcpus = min(leftCPU, capCPU, VMSizing.devCeiling.vcpus)
            let memory = min(leftMemory, capMemory, VMSizing.devCeiling.memoryGiB)
            return Size(vcpus: vcpus, memoryBytes: UInt64(memory) << 30)
        }

        private mutating func devCapPercent(_ demands: [Demand]) -> Int {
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
}
