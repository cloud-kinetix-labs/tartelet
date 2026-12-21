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
        /// The fifth place work can run, which is not a VM.
        public var host: String
    }

    static let hostSummary = "The Mac itself, bare metal with no VM. A stage that starts guests of its own, talks to a USB device, "
        + "signs with the host's keychain or measures the GPU runs here; `layout check --needs` and `--project` say which."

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
                summary: "A template whose per-job copies do build, test and proof runs, "
                    + "as the clean room that catches \"works on my machine\" bugs."
            ),
            ConventionRole(
                role: Role.agt.rawValue,
                summary: "Only for autonomous agents that must not see the operator's SSH keys or dotfiles."
            ),
            ConventionRole(
                role: Role.run.rawValue,
                summary: "A long-lived machine you rely on staying up, such as a VM serving a service you use every day. "
                    + "Keep it protected and off the slot roles; it is there only when you need one."
            ),
            ConventionRole(
                role: Role.qa.rawValue,
                summary: "A persistent, signed-in test guest that agents claim one at a time for hands-on and end-to-end testing. "
                    + "It may be rolled back to its golden image and stopped when idle; it is there only when you need one."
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
        macOSGuestLimit: macOSGuestLimit,
        host: hostSummary
    )

    /// `tartelet help layout`.
    static let helpText = """
    VM layout: how to name and arrange a Mac's VMs.

    Names: \(pattern)
      role  dev, ci, agt, run or qa
      os    mac or lnx
      NN    two digits, as in dev-lnx-01 or ci-mac-01
      A ci template's per-job copies are named <template>-<n>, as in ci-mac-01-1.
      A row takes the conventional name and points at its machine with --guest-name; the machine keeps its own name.

    Minimal layout:
      one dev- VM       \(convention.roles[0].summary)
      one ci- template  \(convention.roles[1].summary)
      an agt- VM        \(convention.roles[2].summary)

    Only when you need one:
      a run- VM         \(convention.roles[3].summary)
      a qa- VM          \(convention.roles[4].summary)
      Neither is a missing role. There is no stg or prd role.

    Where work runs: the host, or a VM.
      host  \(hostSummary)
      vm    A guest of one of the roles above.
      Every listing that names where work runs, such as images list, status, capacity and slots, shows the host as its own row \
    next to the VMs, with a where field that says host or vm.

    macOS guests: Apple allows two at a time on a Mac, so one dev-mac plus one ci-mac copy fills it. \
    A qa VM holds a seat only while it runs. Linux guests do not count toward that limit.

    Commands:
      tartelet layout check            this Mac's VMs against the convention: the host row, each VM's role, what to fix, its macOS seats
      tartelet layout plan --dry-run   the rows and new VMs that would reach the minimal layout; it writes nothing
      Both take --needs TRAITS (hypervisor, usb, keychain, gpu, system-extension, privacy, bluetooth, camera, microphone) \
    and --project DIR, and then say, per stage (build, unit-tests, ci, e2e, release), whether a VM can do it or the host must.
      On a terminal they print tables; --json prints the JSON and --text forces the tables.
      tartelet layout size             a starting split of this Mac between dev and CI: guests, seat presets, pool counts, tuning limits

    vm add, vm copy and slots role add give a hint when a name does not follow the convention. A name is never refused.

    """

    /// The lines an MCP client reads on connecting.
    static let mcpInstructions = """
    VM layout: name VMs \(pattern), role dev, ci, agt, run or qa and os mac or lnx, as in dev-lnx-01 or ci-mac-01.
    Minimal layout: one dev- VM (interactive coding, agents, local services; isolate parallel branches with git worktrees or containers), \
    one ci- template whose per-job copies (<template>-<n>) run build, test and proof, and an agt- VM only for autonomous agents \
    that must not see the operator's SSH keys or dotfiles.
    A run- VM is a long-lived machine the operator relies on staying up: keep it protected and off the slot roles. \
    A qa- VM is a persistent, signed-in test guest that agents claim one at a time and may roll back and stop when idle. \
    Neither is a missing role, and there is no stg or prd role.
    A Mac runs two macOS guests at most, so one dev-mac plus one ci-mac copy fills it; a qa-mac holds a seat only while it runs; Linux guests do not count.
    Work runs on the host (bare metal) or in a VM: listings show the host as its own row with where: host. \
    layout check and layout plan take needs (traits such as hypervisor, usb, keychain, gpu) or project (a directory) \
    and then say which stages (build, unit-tests, ci, e2e, release) need the host.
    Before creating, copying or renaming a VM, run layout check (tool layout_check) and layout plan --dry-run (tool layout_plan). \
    A name is never refused: vm_add, vm_copy and slots_role_add return a hint when it does not follow the convention.
    To size a new Mac, run layout size (tool layout_size) and follow "Size a new Mac" in docs/layout.md: size, validate with analytics host, \
    analytics steps and history import, then tune with analytics diagnose, allocation check and auto-tuning.
    """
}
