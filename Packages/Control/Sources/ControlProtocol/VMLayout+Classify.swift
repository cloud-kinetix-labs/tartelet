import Foundation

extension VMLayout {
    /// What the layout makes of one machine.
    enum Placement: Equatable {
        /// A per-job copy of a template: never judged.
        case clone
        /// In a Tart library Tartelet does not manage, such as a rehearsal's scratch library: counted, never named or sized.
        case foreign
        /// An image other machines or scripts are made from or name: kept as it is, never offered a rename.
        case image(String)
        /// Already named by the convention.
        case named(Name)
        /// A pool template whose saved setting names it: its per-job copies carry its name, so it keeps it.
        case kept(Role, System)
        /// Plays this role and should have a row with a conforming name. The system is nil when it is not known.
        case row(Role, System?, assumed: Bool)
        /// Nothing says what it is for.
        case unnamed
    }

    static func place(_ machine: Machine) -> Placement {
        if machine.use == .runnerClone {
            return .clone
        }
        if !machine.isManaged {
            return .foreign
        }
        if let name = parse(machine.name) {
            return .named(name)
        }
        if machine.use == .poolTemplate, let pool = machine.pool, machine.guest != .other, machine.guest != pool.guest {
            return .image("it is the \(pool.rawValue) pool's template, but it is a \(machine.guest.rawValue) machine")
        }
        if machine.use == .poolTemplate, let system = machine.guest.system {
            return .kept(.ci, system)
        }
        if machine.use != .slotsRole, !Set(words(machine.name)).isDisjoint(with: ["base", "golden", "gold", "image"]) {
            return .image("its name says it is a base or golden image")
        }
        guard let role = classifiedRole(machine) else {
            return .unnamed
        }
        if let system = machine.guest.system {
            return .row(role, system, assumed: false)
        }
        // A VM another tool runs, whose OS nobody declared, is taken for Linux: macOS guests are Tart or Lume machines,
        // which Tartelet reads, and `vm launcher NAME --os` states it when the guess is wrong.
        return .row(role, machine.isLauncher ? .lnx : nil, assumed: machine.isLauncher)
    }

    /// The role a machine plays: what its name says, else a protected VM nothing hands to a preset is a run VM, a macOS
    /// launcher VM that holds a slot role is a qa VM, and any other VM in use is a dev VM.
    static func classifiedRole(_ machine: Machine) -> Role? {
        if let named = nameRole(machine.name) {
            return named
        }
        guard machine.use == .manualVM || machine.use == .slotsRole else {
            return nil
        }
        if machine.isProtected, machine.use != .slotsRole {
            return .run
        }
        if machine.isLauncher, machine.guest == .darwin, machine.use == .slotsRole {
            return .qa
        }
        return .dev
    }

    /// The role of a judged machine, whether it is named, kept by use or in want of a row.
    static func effectiveRole(_ machine: Machine) -> (role: Role, copy: Bool)? {
        switch place(machine) {
        case let .named(name):
            (name.role, name.copy != nil)
        case let .kept(role, _), let .row(role, _, _):
            (role, false)
        case .clone, .foreign, .image, .unnamed:
            nil
        }
    }

    /// Whether the machine takes one of the two macOS seats. A qa VM is stopped when idle, so it holds one only while it runs.
    public static func holdsSeat(_ machine: Machine) -> Bool {
        guard machine.guest == .darwin else {
            return false
        }
        switch place(machine) {
        case .clone, .image:
            return false
        case .foreign:
            return machine.isRunning
        case let .named(name):
            return name.copy == nil && (name.role != .qa || machine.isRunning)
        case let .kept(role, _), let .row(role, _, _):
            return role != .qa || machine.isRunning
        case .unnamed:
            return machine.use != .unused
        }
    }

    static func words(_ name: String) -> [String] {
        name.lowercased().split { !$0.isLetter }.map(String.init)
    }
}
