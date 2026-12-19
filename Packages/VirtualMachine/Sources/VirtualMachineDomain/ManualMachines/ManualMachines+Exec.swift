import Foundation

/// Running a command inside a manual VM. The VM is found by the name `vm list` shows, and the Tart machine it is, or
/// runs, is found for the caller: a library is never named.
extension ManualMachines {
    /// How a guest route names the work that did not happen.
    struct GuestRouteWords {
        var nothing: String
        var launcherVerb: String
        var reach: String

        static let command = GuestRouteWords(
            nothing: "no command was run", launcherVerb: "Run the command on", reach: "run a command in"
        )
        static let copy = GuestRouteWords(
            nothing: "nothing was copied", launcherVerb: "Copy files with", reach: "copy files with"
        )

        var nothingCapitalized: String {
            nothing.prefix(1).uppercased() + nothing.dropFirst()
        }
    }

    /// Runs `command` inside the manual VM named `name` and waits for it to end. Read the VMs first, as `vm start` does:
    /// a VM is refused by name here when it is not running, so nothing is asked of Tart. Once the command started, a
    /// caller that stops waiting ends it; see `ManualMachineHost.exec`.
    public func exec(_ name: String, _ command: GuestCommand) async throws -> GuestCommandResult {
        try await host.exec(try await commandRoute(to: name), command)
    }

    /// The Tart machine a command for the VM named `name` runs in.
    func commandRoute(to name: String, words: GuestRouteWords = .command) async throws -> ManualMachineID {
        let matches = machines.filter { $0.id.name == name }
        guard let machine = matches.first else {
            if let launcher = launchers.first(where: { $0.tartGuestName == name }) {
                throw GuestCommandError(
                    .notFound,
                    "No manual VM is named \(name): it is the Tart machine that launcher VM \(launcher.name) runs, so it is "
                        + "that VM's row. \(words.launcherVerb) \(launcher.name)."
                )
            }
            throw GuestCommandError(.notFound, "No manual VM is named \(name). `tartelet vm list` shows them.")
        }
        guard matches.count == 1 else {
            throw GuestCommandError(.ambiguous, "More than one manual VM is named \(name), so \(words.nothing).")
        }
        if !machine.id.isLauncher {
            guard machine.state == .running else {
                throw Self.notRunning(machine.state, name, words: words)
            }
            return machine.id
        }
        return try await launcherRoute(machine, words: words)
    }

    /// The refusal for a VM that is not running, saying which of the ways it is not.
    static func notRunning(
        _ state: ManualMachineState, _ name: String, words: GuestRouteWords = .command
    ) -> GuestCommandError {
        switch state {
        case .missing:
            return .init(.missing, "Tart no longer lists \(name) in its library, so \(words.nothing).")
        case .libraryUnavailable:
            return .init(.libraryUnavailable, "The Tart library of \(name) is not available, so \(words.nothing).")
        case .stopped, .suspended:
            return .init(
                .notRunning, "\(name) is \(state == .suspended ? "suspended" : "stopped"). Start it first; \(words.nothing)."
            )
        case .starting:
            return .init(
                .notRunning, "\(name) is still starting, so \(words.nothing). Try again once `tartelet vm list` shows it running."
            )
        case .stopping:
            return .init(.notRunning, "\(name) is shutting down, so \(words.nothing).")
        case let .unknown(reason):
            return .init(.notRunning, "The state of \(name) could not be read (\(reason)), so \(words.nothing).")
        case .running:
            return .init(.notRunning, "\(name) is not running now. Try again once `tartelet vm list` shows it running.")
        }
    }

    /// A launcher VM's command runs in the Tart machine named as its guest: the one that runs now, or else one saved
    /// earlier. A launcher VM that runs no Tart machine has no way in: Tartelet only knows the commands saved for it.
    func launcherRoute(_ machine: ManualMachine, words: GuestRouteWords = .command) async throws -> ManualMachineID {
        let name = machine.id.name
        guard let launcher = launcher(machine.id) else {
            throw GuestCommandError(.notFound, "No manual VM is named \(name). `tartelet vm list` shows them.")
        }
        let guest = launcher.tartGuestName
        // The machines this launcher claims, as the last read listed them off the VM list on its row.
        let known = Set(hiddenByLauncher.filter { $0.launcher == launcher.name }.map(\.id)).filter { $0.name == guest }.sorted()
        let running = (await host.runningGuests()).tart.filter { $0.name == guest }
        guard Set(running.map(\.library)).count <= 1 else {
            throw GuestCommandError(
                .ambiguous,
                "More than one running Tart machine is named \(guest), so none can be said to be \(name)'s. \(words.nothingCapitalized)."
            )
        }
        let saved = known.filter { known in !running.contains { $0.library == known.library } }
        guard saved.count <= 1 else {
            throw GuestCommandError(
                .ambiguous, "More than one Tart machine named \(guest) is saved for \(name), so \(words.nothing)."
            )
        }
        if let running = running.first {
            return running
        }
        if let saved = saved.first {
            throw GuestCommandError(
                .notRunning,
                "The Tart machine \(guest) that \(name) runs is not running (Tart library \(saved.library)). Start \(name) first."
            )
        }
        if machine.state == .running {
            throw GuestCommandError(
                .noRoute,
                "\(name) is running, but not as a Tart machine Tartelet can \(words.reach): its own launcher runs it, and "
                    + "no Tart machine named \(guest) is running or saved. Use the VM's own access, such as ssh."
            )
        }
        throw Self.notRunning(machine.state, name, words: words)
    }
}
