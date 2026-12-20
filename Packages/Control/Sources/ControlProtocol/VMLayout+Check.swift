import Foundation

public extension VMLayout {
    struct Seats: Encodable, Equatable, Sendable {
        public var seats: Int
        public var limit: Int
        public var overLimit: Bool
        public var holders: [String]
    }

    struct Unconforming: Encodable, Equatable, Sendable {
        public var name: String
        public var system: String
        public var use: String
        public var suggestion: String?
    }

    struct Report: Encodable, Equatable, Sendable {
        public var convention: String
        public var follows: Bool
        public var conforming: [String]
        public var nonConforming: [Unconforming]
        public var missing: [String]
        public var macOS: Seats
    }

    struct Rename: Encodable, Equatable, Sendable {
        public var from: String
        public var to: String
        public var references: String?
    }

    struct Creation: Encodable, Equatable, Sendable {
        public var name: String
        public var role: String
        public var system: String
    }

    struct Plan: Encodable, Equatable, Sendable {
        public var dryRun: Bool
        public var nothingToDo: Bool
        public var renames: [Rename]
        public var create: [Creation]
        public var macOS: Seats
        public var notes: [String]
    }

    /// This Mac's machines against the convention. A runner clone is a per-job copy and is never judged.
    static func check(_ machines: [Machine]) -> Report {
        let machines = distinct(machines)
        let judged = machines.filter { $0.use != .runnerClone }.sorted { $0.name < $1.name }
        var taken = Set(machines.map(\.name))
        var conforming: [String] = []
        var nonConforming: [Unconforming] = []
        for machine in judged {
            if parse(machine.name) != nil {
                conforming.append(machine.name)
                continue
            }
            var suggestion: String?
            if let system = machine.guest.system, let role = role(named: machine.name, use: machine.use) {
                suggestion = nextName(role: role, system: system, taken: &taken)
            }
            nonConforming.append(Unconforming(
                name: machine.name, system: machine.guest.rawValue, use: machine.use.rawValue, suggestion: suggestion
            ))
        }
        let missing = missingRoles(in: judged)
        let seats = macOSSeats(judged)
        return Report(
            convention: pattern,
            follows: nonConforming.isEmpty && missing.isEmpty && !seats.overLimit,
            conforming: conforming,
            nonConforming: nonConforming,
            missing: missing,
            macOS: seats
        )
    }

    /// The renames and new VMs that would reach the minimal layout. It describes steps and changes nothing.
    static func plan(_ machines: [Machine]) -> Plan {
        let machines = distinct(machines)
        let report = check(machines)
        var renames: [Rename] = []
        for entry in report.nonConforming {
            if let suggestion = entry.suggestion {
                renames.append(Rename(from: entry.name, to: suggestion, references: references(of: entry.use)))
            }
        }
        let renamed = Dictionary(uniqueKeysWithValues: renames.map { ($0.from, $0.to) })
        var projected = machines.map { Machine(name: renamed[$0.name] ?? $0.name, guest: $0.guest, use: $0.use) }
        var taken = Set(projected.map(\.name))
        var creations: [Creation] = []
        for role in [Role.dev, Role.ci] where missingRoles(in: projected.filter { $0.use != .runnerClone }).contains(role.rawValue) {
            let system: System = macOSSeats(projected).seats < macOSGuestLimit ? .mac : .lnx
            let name = nextName(role: role, system: system, taken: &taken)
            projected.append(Machine(name: name, guest: system == .mac ? .darwin : .linux, use: .unused))
            creations.append(Creation(name: name, role: role.rawValue, system: system.rawValue))
        }
        let seats = macOSSeats(projected.filter { $0.use != .runnerClone })
        let unnamed = report.nonConforming.filter { $0.suggestion == nil }.map(\.name)
        let notes = planNotes(projected: projected, seats: seats, unnamed: unnamed)
        return Plan(
            dryRun: true, nothingToDo: renames.isEmpty && creations.isEmpty && notes.isEmpty,
            renames: renames, create: creations, macOS: seats, notes: notes
        )
    }
}

private extension VMLayout {
    static func missingRoles(in machines: [Machine]) -> [String] {
        let names = machines.compactMap { parse($0.name) }
        var missing: [String] = []
        if !names.contains(where: { $0.role == .dev }) {
            missing.append(Role.dev.rawValue)
        }
        if !names.contains(where: { $0.role == .ci && $0.copy == nil }) {
            missing.append(Role.ci.rawValue)
        }
        return missing
    }

    /// macOS VMs the layout expects to run: dev and agt VMs, each ci template, and any other macOS VM that is in use.
    static func macOSSeats(_ machines: [Machine]) -> Seats {
        let holders = machines.filter { $0.guest == .darwin && holdsSeat($0) }.map(\.name).sorted()
        return Seats(seats: holders.count, limit: macOSGuestLimit, overLimit: holders.count > macOSGuestLimit, holders: holders)
    }

    static func holdsSeat(_ machine: Machine) -> Bool {
        if let name = parse(machine.name) {
            return name.copy == nil
        }
        return machine.use != .unused && machine.use != .runnerClone
    }

    static func references(of use: String) -> String? {
        switch Use(rawValue: use) {
        case .poolTemplate:
            "A saved pool setting names it as a template; point the setting at the new name."
        case .slotsRole:
            "The slots plan and role list name it; tag the renamed VM as a role and update the plan."
        case .manualVM:
            "The manual VM list names it; add the renamed VM and remove the old row."
        case .runnerClone, .unused, nil:
            nil
        }
    }

    /// The first machine of each name, so one name in two Tart libraries is judged once.
    static func distinct(_ machines: [Machine]) -> [Machine] {
        var seen = Set<String>()
        return machines.filter { seen.insert($0.name).inserted }
    }

    static func planNotes(projected: [Machine], seats: Seats, unnamed: [String]) -> [String] {
        var templates: [(name: String, parsed: Name)] = []
        for machine in projected where machine.use != .runnerClone {
            if let parsed = parse(machine.name), parsed.copy == nil {
                templates.append((machine.name, parsed))
            }
        }
        var notes: [String] = []
        let devs = templates.filter { $0.parsed.role == .dev }.map(\.name)
        if devs.count > 1 {
            notes.append(
                "The minimal layout has one dev VM; this Mac would have \(devs.count) (\(devs.joined(separator: ", "))). "
                    + "Keep one and retire or repurpose the rest."
            )
        }
        for system in System.allCases {
            let cis = templates.filter { $0.parsed.role == .ci && $0.parsed.system == system }.map(\.name)
            if cis.count > 1 {
                notes.append(
                    "The minimal layout has one \(system.rawValue) ci template; this Mac would have \(cis.count) (\(cis.joined(separator: ", ")))."
                )
            }
        }
        if seats.overLimit {
            notes.append(
                "macOS: \(seats.seats) VMs expect a seat (\(seats.holders.joined(separator: ", "))), "
                    + "and a Mac runs \(macOSGuestLimit) macOS guests at most. Move the extra ones to Linux or retire them."
            )
        }
        if !unnamed.isEmpty {
            notes.append(
                "No name is suggested for \(unnamed.joined(separator: ", ")): its system is not known, or nothing uses it and its "
                    + "name says nothing about a role. Rename it by hand if it should follow the convention."
            )
        }
        return notes
    }
}
