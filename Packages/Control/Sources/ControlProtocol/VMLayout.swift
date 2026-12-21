import Foundation

/// The recommended VM layout: how a Mac's VMs are named and which of them it needs. Everything here is pure, so help,
/// `schema`, the MCP instructions, the name hints and `layout check` and `layout plan` all say the same thing.
public enum VMLayout {
    public enum Role: String, CaseIterable, Sendable {
        case dev
        case ci
        case agt
    }

    public enum System: String, CaseIterable, Sendable {
        case mac
        case lnx
    }

    /// The system `images list` reports; a VM another tool runs is `other` and its system is not known.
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

        public init(name: String, guest: Guest, use: Use) {
            self.name = name
            self.guest = guest
            self.use = use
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
    public static func hint(for name: String, system: System?, taken: Set<String>) -> String? {
        guard parse(name) == nil else {
            return nil
        }
        var text = "`\(name)` does not follow the VM naming convention \(pattern) (role dev, ci or agt; os mac or lnx)."
        if let system {
            var names = taken
            let role = role(named: name, use: .manualVM) ?? .dev
            text += " A conforming name would be `\(nextName(role: role, system: system, taken: &names))`."
        }
        return text + " The name is kept; `tartelet help layout` has the convention."
    }

    static func format(_ role: Role, _ system: System, _ number: Int) -> String {
        "\(role.rawValue)-\(system.rawValue)-\(number < 10 ? "0" : "")\(number)"
    }

    /// The first conforming name for the role and system that nothing on the Mac uses; `taken` gains it.
    static func nextName(role: Role, system: System, taken: inout Set<String>) -> String {
        var number = 1
        while taken.contains(format(role, system, number)) {
            number += 1
        }
        let name = format(role, system, number)
        taken.insert(name)
        return name
    }

    /// The role a machine most likely plays: a pool template is a ci template, else what its name says, else a VM in use is
    /// a dev VM. A machine nothing uses and whose name says nothing, such as a base image, has no role to suggest.
    static func role(named name: String, use: Use) -> Role? {
        if use == .poolTemplate {
            return .ci
        }
        let words = Set(name.lowercased().split { !$0.isLetter }.map(String.init))
        if !words.isDisjoint(with: ["agt", "agent"]) {
            return .agt
        }
        if !words.isDisjoint(with: ["ci", "runner", "template"]) {
            return .ci
        }
        if words.contains("dev") || use != .unused {
            return .dev
        }
        return nil
    }

    private static func digits(_ text: Substring) -> Int? {
        text.allSatisfy { $0.isASCII && $0.isNumber } ? Int(text) : nil
    }
}
