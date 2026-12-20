import ControlProtocol

/// The Macs the VM layout tests judge.
enum VMLayoutFixtures {
    static func machine(_ name: String, _ guest: VMLayout.Guest, _ use: VMLayout.Use) -> VMLayout.Machine {
        VMLayout.Machine(name: name, guest: guest, use: use)
    }

    /// A Mac as it looks before the convention: pool templates, a runner clone, a role, a manual VM, a launcher VM.
    static var oldLayout: [VMLayout.Machine] {
        [
            machine("mac-template", .darwin, .poolTemplate),
            machine("linux-template", .linux, .poolTemplate),
            machine("mac-template-1", .darwin, .runnerClone),
            machine("ci-mac", .darwin, .slotsRole),
            machine("linux-1", .linux, .manualVM),
            machine("base", .darwin, .unused),
            machine("qa-1", .other, .slotsRole),
            machine("lab-2", .darwin, .manualVM)
        ]
    }
}
