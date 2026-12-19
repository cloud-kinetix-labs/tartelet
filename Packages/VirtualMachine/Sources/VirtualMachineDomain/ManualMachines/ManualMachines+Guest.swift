import Foundation

/// Guest address and readiness for the VMs `vm list` shows. Neither call starts or resumes a VM.
extension ManualMachines {
    /// The listed VM named `name`, after a refresh. A Tart machine a launcher VM runs is that launcher's row.
    public func listedMachine(named name: String) throws -> ManualMachine {
        let matches = machines.filter { $0.id.name == name }
        guard let machine = matches.first else {
            if let launcher = launchers.first(where: { $0.tartGuestName == name }) {
                throw GuestAccessError(
                    .notFound,
                    "No manual VM is named \(name): it is the Tart machine that launcher VM \(launcher.name) runs, so it is "
                        + "that VM's row. Ask for \(launcher.name)."
                )
            }
            throw GuestAccessError(.notFound, "No manual VM is named \(name). `tartelet vm list` shows them.")
        }
        guard matches.count == 1 else {
            throw GuestAccessError(.ambiguous, "More than one manual VM is named \(name), so none was read.")
        }
        return machine
    }

    /// The Tart machine whose address and SSH Tartelet can read for this VM. A launcher VM uses the Tart machine it runs.
    public func tartGuest(for machine: ManualMachine) async throws -> ManualMachineID {
        let name = machine.id.name
        if !machine.id.isLauncher {
            try Self.requireRunning(machine)
            return machine.id
        }
        guard let launcher = launcher(machine.id) else {
            throw GuestAccessError(.notFound, "No manual VM is named \(name). `tartelet vm list` shows them.")
        }
        try Self.requireRunning(machine)
        let guest = launcher.tartGuestName
        let known = Set(hiddenByLauncher.filter { $0.launcher == launcher.name }.map(\.id)).filter { $0.name == guest }.sorted()
        let running = (await host.runningGuests()).tart.filter { $0.name == guest }
        guard Set(running.map(\.library)).count <= 1 else {
            throw GuestAccessError(
                .ambiguous, "More than one running Tart machine is named \(guest), so none can be said to be \(name)'s."
            )
        }
        let saved = known.filter { known in !running.contains { $0.library == known.library } }
        guard saved.count <= 1 else {
            throw GuestAccessError(
                .ambiguous, "More than one Tart machine named \(guest) is saved for \(name)."
            )
        }
        if let running = running.first {
            return running
        }
        if saved.first != nil {
            throw GuestAccessError(
                .notRunning, "The Tart machine \(guest) that \(name) runs is not running. Start \(name) first."
            )
        }
        throw GuestAccessError(
            .noRoute,
            "\(name) is running, but not as a Tart machine Tartelet can read an address from: its own launcher runs it, and "
                + "no Tart machine named \(guest) is running or saved. Use the VM's own access, such as ssh."
        )
    }

    /// One reading of the guest's address. The VM must already be running; this never starts it.
    public func readGuestAddress(of name: String) async throws -> String {
        try await readGuestSSHTarget(of: name).address
    }

    /// Address and system of the Tart machine behind this VM, so SSH uses that guest's pool login.
    public func readGuestSSHTarget(of name: String) async throws -> GuestSSHTarget {
        let machine = try listedMachine(named: name)
        let guest = try await tartGuest(for: machine)
        do {
            let address = try await host.ipAddress(of: guest).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !address.isEmpty else {
                throw GuestAccessError(.noAddress, "\(name) is running, but Tart has no IP address for it yet.")
            }
            let os = (try? await host.spec(of: guest))?.os ?? machine.spec?.os ?? .macOS
            return GuestSSHTarget(address: address, os: os)
        } catch let error as GuestAccessError {
            throw error
        } catch {
            throw GuestAccessError(.noAddress, "\(name) is running, but Tart has no IP address for it yet.")
        }
    }

    static func requireRunning(_ machine: ManualMachine) throws {
        guard machine.state == .running else {
            throw notRunningAccess(machine.state, machine.id.name)
        }
    }

    static func notRunningAccess(_ state: ManualMachineState, _ name: String) -> GuestAccessError {
        switch state {
        case .missing:
            return .init(.missing, "Tart no longer lists \(name) in its library.")
        case .libraryUnavailable:
            return .init(.libraryUnavailable, "The Tart library of \(name) is not available.")
        case .stopped, .suspended:
            return .init(.notRunning, "\(name) is \(state == .suspended ? "suspended" : "stopped"). Start it first.")
        case .starting:
            return .init(.notRunning, "\(name) is still starting. Try again once `tartelet vm list` shows it running.")
        case .stopping:
            return .init(.notRunning, "\(name) is shutting down.")
        case let .unknown(reason):
            return .init(.notRunning, "The state of \(name) could not be read (\(reason)).")
        case .running:
            return .init(.notRunning, "\(name) is not running now. Try again once `tartelet vm list` shows it running.")
        }
    }
}
