import Foundation
import VirtualMachineDomain

/// Running a command in a guest through `tart exec`.
extension TartManualMachineHost {
    /// Runs the command in the machine's own library, as given: no shell, and its standard input only when it has any.
    /// What Tart says about a command that never ran is told apart from what the command printed.
    public func exec(_ id: ManualMachineID, _ command: GuestCommand) async throws -> GuestCommandResult {
        var arguments = ["exec"]
        if !command.standardInput.isEmpty {
            arguments.append("-i")
        }
        arguments.append(id.name)
        arguments += command.user.map { ["sudo", "-H", "-n", "-u", $0, "--"] } ?? []
        arguments += command.arguments
        let result: GuestCommandResult
        do {
            result = try await runGuestCommand(try locateTart(), arguments, ["TART_HOME": id.library], command)
        } catch GuestCommandProcessError.timedOut {
            throw GuestCommandError(
                .timedOut,
                "The command in \(id.name) did not finish within \(command.timeout.components.seconds) s, so Tartelet stopped "
                    + "waiting and ended its Tart session. The command itself may still be running in \(id.name): look there "
                    + "before running it again. One that leaves a background process holding its output open is waited for until "
                    + "that process exits; redirect its output, or give a longer --timeout."
            )
        } catch let error as GuestCommandError {
            throw error
        } catch {
            throw GuestCommandError(.tart, "Tart could not run a command in \(id.name): \(error.localizedDescription)")
        }
        if let failure = Self.failure(behind: result, name: id.name) {
            throw failure
        }
        return result
    }

    /// What Tart says of a command that never ran, as opposed to what the command printed. The guest agent answers 125
    /// with no output at all when it could not start the command, for a program that is not on its own PATH.
    static func failure(behind result: GuestCommandResult, name: String) -> GuestCommandError? {
        let said = result.stderr.trimmingCharacters(in: .newlines)
        if result.exitCode == 125, result.stdout.isEmpty, result.stderr.isEmpty {
            return GuestCommandError(
                .guestAgent,
                "The Tart guest agent of \(name) could not start the command: it answered with exit code 125 and no output, "
                    + "so nothing ran. Most often the program is not on the guest agent's PATH, so give its full path in the guest. "
                    + "Or the guest can no longer start processes at all."
            )
        }
        if said.contains("is the Tart Guest Agent running?") {
            return GuestCommandError(.guestAgent, "\(name) runs, but its Tart guest agent did not answer, so nothing ran: \(said)")
        }
        if result.stdout.isEmpty, said == "VM \"\(name)\" is not running" {
            return GuestCommandError(.notRunning, "\(name) stopped before the command could run, so nothing was run in it.")
        }
        if result.stdout.isEmpty, said == "the specified VM \"\(name)\" does not exist" {
            return GuestCommandError(.missing, "Tart no longer lists \(name) in its library, so no command was run.")
        }
        return nil
    }

    static func runGuestCommand(
        _ executable: String, _ arguments: [String], _ environment: [String: String], _ command: GuestCommand
    ) async throws -> GuestCommandResult {
        try await GuestCommandProcess.run(executable: executable, arguments: arguments, environment: environment, command: command)
    }
}
