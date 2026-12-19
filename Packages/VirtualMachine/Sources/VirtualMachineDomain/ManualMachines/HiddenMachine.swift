import Foundation

/// A Tart machine left off the list because a launcher VM claims its name, so the launcher has one row. Most of the
/// time that is the launcher's own guest and nothing is worth saying; `doubt` is set when it may be a different machine.
public struct HiddenMachine: Equatable, Sendable {
    public enum Doubt: Equatable, Sendable {
        /// The machine runs but the launcher VM does not report running, so the launcher is not what runs it.
        case launcherNotRunning(launcherState: String)
        /// The launcher VM named it by its own name and runs its guest in `ownLibrary`, or in none Tartelet can find.
        case otherLibrary(ownLibrary: String?)
    }

    public var id: ManualMachineID
    /// The launcher VM whose row stands for it.
    public var launcher: String
    public var doubt: Doubt?

    public init(id: ManualMachineID, launcher: String, doubt: Doubt? = nil) {
        self.id = id
        self.launcher = launcher
        self.doubt = doubt
    }

    /// What to tell the operator; nil when the launcher is simply running its own guest.
    public var note: String? {
        let shown = "\(id.name) (Tart library \(id.library)) is not listed on its own: launcher VM \(launcher) claims that name."
        let remedy = "If it is a different machine, set the launcher's guest name to the machine it really runs."
        switch doubt {
        case nil:
            return nil
        case let .launcherNotRunning(state):
            return "\(shown) The machine runs, but \(launcher) reports \(state), so it may not be \(launcher)'s. \(remedy)"
        case let .otherLibrary(ownLibrary):
            let own = ownLibrary.map { "Its own guest runs in \($0)" } ?? "No running guest of \(launcher) was found to compare with"
            return "\(shown) \(own), so this one may not be \(launcher)'s. \(remedy)"
        }
    }

    /// Which of the machines a launcher claims leave the operator in doubt. Pure: the guests that run now, the saved
    /// references to such machines with whether each runs, the launchers, and what each launcher's status says.
    static func find(
        runningGuests: [ManualMachineID], references: [(id: ManualMachineID, isRunning: Bool)],
        launchers: [LauncherMachine], states: [ManualMachineID: ManualMachineState]
    ) -> [HiddenMachine] {
        let running = Set(runningGuests + references.filter(\.isRunning).map(\.id))
        return Set(runningGuests + references.map(\.id)).sorted().compactMap { id in
            guard let launcher = launchers.first(where: { $0.tartGuestName == id.name }) else {
                return nil
            }
            let state = states[launcher.id] ?? .unknown("not read yet")
            let launcherRuns = state == .running || state == .starting || state == .stopping
            let ownLibraries = Set(running.filter { $0.name == launcher.tartGuestName }.map(\.library))
            let ownLibrary = launcherRuns && ownLibraries.count == 1 ? ownLibraries.first : nil
            let named = launcher.guestName.map { !$0.isEmpty } ?? false
            let doubt: Doubt?
            if running.contains(id) && !launcherRuns {
                doubt = .launcherNotRunning(launcherState: Self.describe(state))
            } else if !named && id.library != ownLibrary {
                doubt = .otherLibrary(ownLibrary: ownLibrary)
            } else {
                doubt = nil
            }
            return HiddenMachine(id: id, launcher: launcher.name, doubt: doubt)
        }
    }

    private static func describe(_ state: ManualMachineState) -> String {
        switch state {
        case .unknown:
            "an unreadable state"
        default:
            "stopped"
        }
    }
}
