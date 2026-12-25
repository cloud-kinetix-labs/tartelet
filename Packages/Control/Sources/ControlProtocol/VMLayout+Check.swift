import Foundation

public extension VMLayout {
    struct Seats: Encodable, Equatable, Sendable {
        public var seats: Int
        public var limit: Int
        public var overLimit: Bool
        public var holders: [String]
    }

    /// The Mac itself: the fifth place work can run, with no VM between it and the hardware.
    struct HostPlace: Equatable, Sendable {
        public var name: String
        public var cpus: Int
        public var memoryBytes: UInt64

        public init(name: String, cpus: Int, memoryBytes: UInt64) {
            self.name = name
            self.cpus = cpus
            self.memoryBytes = memoryBytes
        }
    }

    /// One row of the machines listing: the host first, then each VM, each saying where it runs.
    struct Place: Encodable, Equatable, Sendable {
        /// `host` for the Mac itself and `vm` for a guest.
        public var `where`: String
        public var name: String
        public var system: String
        public var state: String
        public var role: String?
        /// `host`, `conforming`, `row`, `kept`, `image`, `unmanaged`, `unnamed`.
        public var status: String
        public var suggestion: String?
        public var cpus: Int?
        public var memoryBytes: UInt64?
    }

    struct Unconforming: Encodable, Equatable, Sendable {
        public var name: String
        public var system: String
        public var use: String
        public var role: String?
        /// A conforming name for a row that points at this machine; absent when its system or role is not known.
        public var suggestion: String?
        /// Set when the system was taken for Linux because nobody declared a launcher VM's OS.
        public var assumedSystem: Bool?
    }

    struct Problem: Encodable, Equatable, Sendable {
        public var machine: String
        public var problem: String
        public var fix: String?
    }

    struct Report: Encodable, Equatable, Sendable {
        public var staleReferences: [StaleReference]
        public var convention: String
        public var follows: Bool
        public var places: [Place]
        public var conforming: [String]
        public var nonConforming: [Unconforming]
        public var missing: [String]
        public var problems: [Problem]
        public var macOS: Seats
        public var host: HostNeeds?
        /// Why the running guests could not be read; a guest of another tool may then be missing from `places` and `macOS`.
        public var guestsUnknownReason: String?
    }

    struct Row: Encodable, Equatable, Sendable {
        public var machine: String
        public var row: String
        public var role: String
        /// Commands that add the row and carry the machine's protection and slot role to it. None unprotects or removes a protected VM.
        public var steps: [String]
        /// What a person has to do or decide: the plan never does it, such as unprotecting and removing the old row of a protected VM.
        public var byHand: [String]
    }

    struct Creation: Encodable, Equatable, Sendable {
        public var name: String
        public var role: String
        public var system: String
    }

    struct Plan: Encodable, Equatable, Sendable {
        public var staleReferences: [StaleReference]
        public var dryRun: Bool
        public var nothingToDo: Bool
        public var places: [Place]
        public var rows: [Row]
        public var create: [Creation]
        public var problems: [Problem]
        public var macOS: Seats
        public var notes: [String]
        public var host: HostNeeds?
        public var guestsUnknownReason: String?
    }

    /// This Mac's machines against the convention. A runner clone is a per-job copy and is never judged.
    static func check(
        _ everything: [Machine], host: HostPlace? = nil, needs: HostNeeds? = nil, staleReferences: [StaleReference] = [],
        guestsUnknownReason: String? = nil
    ) -> Report {
        let (machines, dropped) = distinct(everything)
        let judged = machines.filter { $0.use != .runnerClone }.sorted { $0.name < $1.name }
        var taken = Set(machines.map(\.name)).union(staleReferences.map(\.name))
        var conforming: [String] = []
        var nonConforming: [Unconforming] = []
        var places: [Place] = host.map { [hostPlace($0)] } ?? []
        for machine in judged {
            var suggestion: String?
            var status = "unnamed"
            let placement = place(machine)
            switch placement {
            case .named:
                conforming.append(machine.name)
                status = "conforming"
            case let .row(role, system, assumed):
                if let system {
                    suggestion = nextName(role: role, system: system, taken: &taken, preferring: machine.name)
                }
                nonConforming.append(Unconforming(
                    name: machine.name, system: machine.guest.rawValue, use: machine.use.rawValue, role: role.rawValue,
                    suggestion: suggestion, assumedSystem: assumed ? true : nil
                ))
                status = "row"
            case .unnamed:
                nonConforming.append(Unconforming(name: machine.name, system: machine.guest.rawValue, use: machine.use.rawValue))
            case .kept:
                status = "kept"
            case .image:
                status = "image"
            case .foreign:
                status = "unmanaged"
            case .clone:
                continue
            }
            places.append(vmPlace(machine, status: status, suggestion: suggestion))
        }
        let problems = problems(judged)
        let seats = macOSSeats(judged + dropped.filter { $0.use != .runnerClone })
        let missing = missingRoles(in: judged)
        return Report(
            staleReferences: staleReferences, convention: pattern,
            follows: nonConforming.isEmpty && missing.isEmpty && !seats.overLimit && problems.isEmpty,
            places: places, conforming: conforming, nonConforming: nonConforming, missing: missing, problems: problems,
            macOS: seats, host: needs, guestsUnknownReason: guestsUnknownReason
        )
    }

    /// The rows and new VMs that would reach the minimal layout. It describes steps and changes nothing. A machine keeps its
    /// own name: a row takes the conventional name and points at the machine with `--guest-name`.
    static func plan(
        _ everything: [Machine], host: HostPlace? = nil, needs: HostNeeds? = nil, staleReferences: [StaleReference] = [],
        guestsUnknownReason: String? = nil
    ) -> Plan {
        let (machines, dropped) = distinct(everything)
        let report = check(
            everything, host: host, needs: needs, staleReferences: staleReferences, guestsUnknownReason: guestsUnknownReason
        )
        var rows: [Row] = []
        for entry in report.nonConforming {
            if let suggestion = entry.suggestion, let role = entry.role, let machine = machines.first(where: { $0.name == entry.name }) {
                let system = parse(suggestion)?.system ?? .lnx
                let how = steps(for: machine, row: suggestion, system: system)
                rows.append(Row(machine: entry.name, row: suggestion, role: role, steps: how.steps, byHand: how.byHand))
            }
        }
        var projected = machines.filter { $0.use != .runnerClone }
        for row in rows {
            guard let index = projected.firstIndex(where: { $0.name == row.machine }) else {
                continue
            }
            var named = projected[index]
            named.name = row.row
            named.use = .manualVM
            projected[index] = named
        }
        var taken = Set(machines.map(\.name)).union(rows.map(\.row)).union(staleReferences.map(\.name))
        var creations: [Creation] = []
        for role in [Role.dev, Role.ci] where missingRoles(in: projected).contains(role.rawValue) {
            let system: System = macOSSeats(projected).seats < macOSGuestLimit ? .mac : .lnx
            let name = nextName(role: role, system: system, taken: &taken)
            projected.append(Machine(name: name, guest: system == .mac ? .darwin : .linux, use: .unused))
            creations.append(Creation(name: name, role: role.rawValue, system: system.rawValue))
        }
        let seats = macOSSeats(projected + dropped.filter { $0.use != .runnerClone })
        var notes = planNotes(machines: machines, projected: projected, seats: seats, report: report)
        if rows.contains(where: { $0.steps.contains { $0.contains("<START>") } }) {
            notes.append(
                "<START>, <STOP> and <STATUS> are the commands your VM tool provides to start, stop and read the status of that VM. "
                    + "`tartelet vm launcher NAME` shows what a launcher VM already has saved."
            )
        }
        return Plan(
            staleReferences: staleReferences, dryRun: true,
            nothingToDo: rows.isEmpty && creations.isEmpty && notes.isEmpty && report.problems.isEmpty,
            places: report.places, rows: rows, create: creations, problems: report.problems, macOS: seats, notes: notes, host: needs,
            guestsUnknownReason: guestsUnknownReason
        )
    }
}

extension VMLayout {
    static func hostPlace(_ host: HostPlace) -> Place {
        Place(
            where: "host", name: host.name, system: Guest.darwin.rawValue, state: "running", role: nil, status: "host",
            suggestion: nil, cpus: host.cpus, memoryBytes: host.memoryBytes
        )
    }

    static func vmPlace(_ machine: Machine, status: String, suggestion: String?) -> Place {
        let role: Role? = switch place(machine) {
        case let .named(name):
            name.role
        case let .kept(role, _), let .row(role, _, _):
            role
        case .clone, .foreign, .image, .unnamed:
            nil
        }
        return Place(
            where: "vm", name: machine.name, system: machine.guest.rawValue, state: machine.isRunning ? "running" : "stopped",
            role: role?.rawValue, status: status, suggestion: suggestion, cpus: nil, memoryBytes: nil
        )
    }

    /// Only dev and ci can be missing: a run VM, a qa VM and an agt VM are there only when someone needs one.
    static func missingRoles(in machines: [Machine]) -> [String] {
        let roles = machines.compactMap(effectiveRole)
        var missing: [String] = []
        if !roles.contains(where: { $0.role == .dev && !$0.copy }) {
            missing.append(Role.dev.rawValue)
        }
        if !roles.contains(where: { $0.role == .ci && !$0.copy }) {
            missing.append(Role.ci.rawValue)
        }
        return missing
    }

    /// macOS VMs the layout expects to run: dev, agt and run VMs, each ci template, a qa VM while it runs, and any other macOS
    /// VM that is in use.
    static func macOSSeats(_ machines: [Machine]) -> Seats {
        let holders = machines.filter(holdsSeat).map(\.name).sorted()
        return Seats(seats: holders.count, limit: macOSGuestLimit, overLimit: holders.count > macOSGuestLimit, holders: holders)
    }

    /// What is wrong with a machine regardless of its name: a run VM that is not protected or holds a slot role, and a pool
    /// template that is the wrong system for its pool.
    static func problems(_ machines: [Machine]) -> [Problem] {
        var problems: [Problem] = []
        for machine in machines {
            if machine.use == .poolTemplate, let pool = machine.pool, machine.guest != .other, machine.guest != pool.guest {
                problems.append(Problem(
                    machine: machine.name,
                    problem: "A pool template of the wrong system: it is the \(pool.rawValue) pool's template, but it is a \(machine.guest.rawValue) machine.",
                    fix: templateFix(machine, in: machines)
                ))
            }
            guard case let .named(name) = place(machine) else {
                continue
            }
            if let system = machine.guest.system, system != name.system, machine.isManaged {
                problems.append(Problem(
                    machine: machine.name,
                    problem: "Named for \(name.system.rawValue), but it is a \(machine.guest.rawValue) machine.", fix: nil
                ))
            }
            guard name.role == .run else {
                continue
            }
            if !machine.isProtected {
                problems.append(Problem(
                    machine: machine.name, problem: "A run VM is a machine you rely on staying up, and it is not protected.",
                    fix: "tartelet vm protect \(machine.name) on"
                ))
            }
            if machine.use == .slotsRole {
                problems.append(Problem(
                    machine: machine.name, problem: "A run VM holds a slot role, so a preset can stop it or hand its seat over.",
                    fix: "tartelet slots role remove \(machine.name)"
                ))
            }
        }
        return problems
    }

    private static func templateFix(_ machine: Machine, in machines: [Machine]) -> String {
        guard let pool = machine.pool else {
            return "tartelet settings set <pool>.template NAME"
        }
        let candidates = machines.filter { $0.guest == pool.guest && $0.isManaged && $0.use != .runnerClone && $0.name != machine.name }
        let named = candidates.count == 1 ? candidates[0].name : "NAME"
        return "tartelet settings set \(pool.rawValue).template \(named)"
    }

    /// The commands that adopt a machine into a row and what is left to a person. A protected VM is never unprotected or
    /// removed here: the row is added beside it and protected too, and removing the old row is the person's call.
    static func steps(for machine: Machine, row: String, system: System) -> (steps: [String], byHand: [String]) {
        let known = machine.guestName ?? (machine.isLauncher ? nil : machine.name)
        let os = system == .mac ? "macos" : "linux"
        let old = quoted(machine.name)
        var steps = [
            "tartelet vm add \(row) --launcher --guest-name \(known.map(quoted) ?? "<GUEST NAME>") --os \(os) --start <START> --stop <STOP> --status <STATUS>"
        ]
        var byHand: [String] = []
        if known == nil {
            byHand.append(
                "Name the guest \(machine.name) runs in --guest-name: for a QEMU VM, the `-name` of its process. "
                    + "`tartelet vm launcher \(old)` shows the name saved now, which Tartelet could not match to a running guest."
            )
        }
        let holdsRole = machine.use == .slotsRole
        if machine.isProtected {
            if holdsRole {
                byHand.append("`\(machine.name)` is protected and holds a slot role: move the role to \(row) yourself, with `tartelet slots role remove \(old)` and `tartelet slots role add \(row)`.")
            }
            steps.append("tartelet vm protect \(row) on")
            if machine.isLauncher {
                byHand.append(
                    "`\(machine.name)` stays protected and listed beside \(row). To retire the old row, run `tartelet vm protect \(old) off` "
                        + "and then `tartelet vm remove \(old)` yourself; the plan never does either."
                )
            }
            return (steps, byHand)
        }
        if holdsRole {
            steps.append("tartelet slots role remove \(old)")
        }
        if machine.isLauncher, machine.use == .manualVM || holdsRole {
            steps.append("tartelet vm remove \(old)")
        }
        if holdsRole {
            steps.append("tartelet slots role add \(row)")
        }
        return (steps, byHand)
    }

    /// A name as one shell word: as it is when it is plain, else in single quotes, because a QEMU guest's name may hold spaces.
    static func quoted(_ name: String) -> String {
        let plain = !name.isEmpty && !name.hasPrefix("-") && name.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "._-/".contains($0)) }
        return plain ? name : "'" + name.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// The first machine of each name, preferring one Tartelet manages, so a same-named guest in a library it does not manage
    /// never shadows it. `dropped` keeps the others, which still hold macOS seats while they run.
    static func distinct(_ machines: [Machine]) -> (kept: [Machine], dropped: [Machine]) {
        var chosen: [String: Machine] = [:]
        var order: [String] = []
        var dropped: [Machine] = []
        for machine in machines {
            guard let current = chosen[machine.name] else {
                chosen[machine.name] = machine
                order.append(machine.name)
                continue
            }
            if !current.isManaged, machine.isManaged {
                dropped.append(current)
                chosen[machine.name] = machine
            } else {
                dropped.append(machine)
            }
        }
        return (order.compactMap { chosen[$0] }, dropped)
    }
}
