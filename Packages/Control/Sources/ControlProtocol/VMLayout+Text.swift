import Foundation

public extension VMLayout {
    struct ConventionRole: Encodable, Equatable, Sendable {
        public var role: String
        public var summary: String
    }

    struct ConventionSystem: Encodable, Equatable, Sendable {
        public var code: String
        public var system: String
    }

    struct Convention: Encodable, Equatable, Sendable {
        public var name: String
        public var roles: [ConventionRole]
        public var systems: [ConventionSystem]
        public var copies: String
        public var minimalLayout: [String]
        public var macOSGuestLimit: Int
    }

    static let convention = Convention(
        name: pattern,
        roles: [
            ConventionRole(
                role: Role.dev.rawValue,
                summary: "Interactive coding, coding agents and local services in containers. "
                    + "Parallel agent branches are isolated with git worktrees or containers inside it."
            ),
            ConventionRole(
                role: Role.ci.rawValue,
                summary: "A template whose per-job copies do build, test, e2e and proof runs, "
                    + "as the clean room that catches \"works on my machine\" bugs."
            ),
            ConventionRole(
                role: Role.agt.rawValue,
                summary: "Only for autonomous agents that must not see the operator's SSH keys or dotfiles."
            )
        ],
        systems: [
            ConventionSystem(code: System.mac.rawValue, system: "macOS"),
            ConventionSystem(code: System.lnx.rawValue, system: "Linux")
        ],
        copies: "<template>-<n>, such as ci-mac-01-1",
        minimalLayout: [
            "one dev- VM",
            "one ci- template, run as per-job copies",
            "an agt- VM only when an autonomous agent must not see the operator's keys or dotfiles"
        ],
        macOSGuestLimit: macOSGuestLimit
    )

    /// `tartelet help layout`.
    static let helpText = """
    VM layout: how to name and arrange a Mac's VMs.

    Names: \(pattern)
      role  dev, ci or agt
      os    mac or lnx
      NN    two digits, as in dev-lnx-01 or ci-mac-01
      A ci template's per-job copies are named <template>-<n>, as in ci-mac-01-1.

    Minimal layout:
      one dev- VM       \(convention.roles[0].summary)
      one ci- template  \(convention.roles[1].summary)
      an agt- VM        \(convention.roles[2].summary)

    macOS guests: Apple allows two at a time on a Mac, so one dev-mac plus one ci-mac copy fills it. \
    Linux guests do not count toward that limit.

    Commands:
      tartelet layout check            this Mac's VM names against the convention, the roles it lacks, and its macOS seats
      tartelet layout plan --dry-run   the renames and new VMs that would reach the minimal layout; it writes nothing
      tartelet layout size             a starting split of this Mac between dev and CI: guests, seat presets, pool counts, tuning limits

    vm add, vm copy and slots role add give a hint when a name does not follow the convention. A name is never refused.

    """

    /// The lines an MCP client reads on connecting.
    static let mcpInstructions = """
    VM layout: name VMs \(pattern), role dev, ci or agt and os mac or lnx, as in dev-lnx-01 or ci-mac-01.
    Minimal layout: one dev- VM (interactive coding, agents, local services; isolate parallel branches with git worktrees or containers), \
    one ci- template whose per-job copies (<template>-<n>) run build, test, e2e and proof, and an agt- VM only for autonomous agents \
    that must not see the operator's SSH keys or dotfiles.
    A Mac runs two macOS guests at most, so one dev-mac plus one ci-mac copy fills it; Linux guests do not count.
    Before creating, copying or renaming a VM, run layout check (tool layout_check) and layout plan --dry-run (tool layout_plan). \
    A name is never refused: vm_add, vm_copy and slots_role_add return a hint when it does not follow the convention.
    To size a new Mac, run layout size (tool layout_size) and follow "Size a new Mac" in docs/layout.md: size, validate with analytics host, \
    analytics steps and history import, then tune with analytics diagnose, allocation check and auto-tuning.
    """
}
