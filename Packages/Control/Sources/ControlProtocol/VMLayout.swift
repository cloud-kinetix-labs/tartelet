import Foundation

/// The recommended VM layout: how a Mac's VMs are named and which of them it needs. Everything here is pure, so help,
/// `schema`, the MCP instructions, the name hints and `layout check` and `layout plan` all say the same thing.
public enum VMLayout {
    public enum Role: String, CaseIterable, Sendable {
        case dev
        case ci
        case agt
        case run
        case qa
    }

    public enum System: String, CaseIterable, Sendable {
        case mac
        case lnx
    }

    /// The system `images list` reports; a VM another tool runs is `other` unless its OS was declared.
    public enum Guest: String, Sendable {
        case darwin
        case linux
        case other

        var system: System? {
            switch self {
            case .darwin:
                .mac
            case .linux:
                .lnx
            case .other:
                nil
            }
        }
    }

    /// How a machine is used, as `images list` reports it.
    public enum Use: String, Sendable {
        case poolTemplate
        case slotsRole
        case manualVM
        case runnerClone
        case unused
    }

    /// The runner pool a saved setting points a template at.
    public enum Pool: String, Sendable {
        case macOS
        case linux

        var guest: Guest {
            self == .macOS ? .darwin : .linux
        }
    }

    public struct Name: Equatable, Sendable {
        public var role: Role
        public var system: System
        public var number: Int
        /// The per-job copy number of a ci template, as in `ci-mac-01-3`.
        public var copy: Int?

        public init(role: Role, system: System, number: Int, copy: Int? = nil) {
            self.role = role
            self.system = system
            self.number = number
            self.copy = copy
        }
    }

    public struct Machine: Equatable, Sendable {
        public var name: String
        public var guest: Guest
        public var use: Use
        public var isProtected: Bool
        public var isRunning: Bool
        /// False for a guest in a Tart library other than the selected one: Tartelet counts it but never names or sizes it.
        public var isManaged: Bool
        public var isLauncher: Bool
        /// The pool whose saved template setting names this machine.
        public var pool: Pool?
        /// The machine a launcher VM's row points at; the row's own name when none is declared.
        public var guestName: String?

        public init(
            name: String, guest: Guest, use: Use, isProtected: Bool = false, isRunning: Bool = false, isManaged: Bool = true,
            isLauncher: Bool = false, pool: Pool? = nil, guestName: String? = nil
        ) {
            self.name = name
            self.guest = guest
            self.use = use
            self.isProtected = isProtected
            self.isRunning = isRunning
            self.isManaged = isManaged
            self.isLauncher = isLauncher
            self.pool = pool
            self.guestName = guestName
        }
    }

    public static let macOSGuestLimit = 2
    public static let pattern = "<role>-<os>-<NN>"

    /// The name as the convention reads it, or nil when it does not follow it.
    public static func parse(_ name: String) -> Name? {
        let parts = name.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3 || parts.count == 4,
              let role = Role(rawValue: String(parts[0])),
              let system = System(rawValue: String(parts[1])),
              parts[2].count >= 2, let number = digits(parts[2]), number >= 1 else {
            return nil
        }
        guard parts.count == 4 else {
            return Name(role: role, system: system, number: number)
        }
        guard let copy = digits(parts[3]) else {
            return nil
        }
        return Name(role: role, system: system, number: number, copy: copy)
    }

    /// A non-fatal hint for a name that does not follow the convention; nil when it does. A name is never refused.
    /// `role` is the role the new VM is known to play (a `slots role add` VM holds a slot role, for one); without it
    /// the name's own words decide, and a VM in use is a dev VM.
    public static func hint(for name: String, system: System?, taken: Set<String>, role known: Role? = nil) -> String? {
        guard parse(name) == nil else {
            return nil
        }
        var text = "`\(name)` does not follow the VM naming convention \(pattern) (role dev, ci, agt, run or qa; os mac or lnx)."
        if let system {
            var names = taken
            let role = known ?? role(named: name, use: .manualVM) ?? .dev
            text += " A conforming name would be `\(nextName(role: role, system: system, taken: &names))`."
        }
        return text + " The name is kept; `tartelet help layout` has the convention."
    }

    /// The hint for a VM that holds a slot role: a `run-` VM is a machine to keep up, so a slot role is a mismatch.
    public static func slotRoleHint(for name: String, system: System?, taken: Set<String>) -> [String] {
        var hints: [String] = []
        if let parsed = parse(name), parsed.role == .run {
            hints.append(
                "`\(name)` is a run VM: a machine you rely on staying up. A slot role lets a preset stop or hand it over, "
                    + "so keep it off the slot roles (`tartelet slots role remove \(name)`)."
            )
        } else if let hint = hint(for: name, system: system, taken: taken, role: nameRole(name) ?? .qa) {
            hints.append(hint)
        }
        return hints
    }

    static func format(_ role: Role, _ system: System, _ number: Int) -> String {
        "\(role.rawValue)-\(system.rawValue)-\(number < 10 ? "0" : "")\(number)"
    }

    /// The first conforming name for the role and system that nothing on the Mac uses; `taken` gains it. A machine's own
    /// trailing number (`omarchy2`) is kept when that name is free, so `omarchy2` becomes `dev-lnx-02` and not `-01`.
    static func nextName(role: Role, system: System, taken: inout Set<String>, preferring machine: String? = nil) -> String {
        var number = machine.flatMap(trailingNumber) ?? 1
        if taken.contains(format(role, system, number)) {
            number = 1
        }
        while taken.contains(format(role, system, number)) {
            number += 1
        }
        let name = format(role, system, number)
        taken.insert(name)
        return name
    }

    /// The role a machine most likely plays by its name alone: `run`, `qa`, `agt`, `ci`, `dev`, or nothing.
    static func nameRole(_ name: String) -> Role? {
        let words = Set(name.lowercased().split { !$0.isLetter }.map(String.init))
        if !words.isDisjoint(with: ["agt", "agent"]) {
            return .agt
        }
        if words.contains("qa") {
            return .qa
        }
        if words.contains("run") {
            return .run
        }
        if !words.isDisjoint(with: ["ci", "runner", "template"]) {
            return .ci
        }
        return words.contains("dev") ? .dev : nil
    }

    /// The role a machine most likely plays: a pool template is a ci template, else what its name says, else a VM in use is
    /// a dev VM. A machine nothing uses and whose name says nothing, such as a base image, has no role to suggest.
    static func role(named name: String, use: Use) -> Role? {
        if use == .poolTemplate {
            return .ci
        }
        return nameRole(name) ?? (use != .unused ? .dev : nil)
    }

    private static func digits(_ text: Substring) -> Int? {
        text.allSatisfy { $0.isASCII && $0.isNumber } ? Int(text) : nil
    }

    private static func trailingNumber(_ name: String) -> Int? {
        let tail = String(name.reversed().prefix(while: \.isNumber).reversed())
        guard let number = Int(tail), (1 ... 99).contains(number) else {
            return nil
        }
        return number
    }
}
