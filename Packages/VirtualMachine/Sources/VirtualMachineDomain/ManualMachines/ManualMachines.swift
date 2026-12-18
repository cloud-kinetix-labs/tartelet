import Darwin
import Foundation
import Observation

public protocol ManualMachineHost: AnyObject, Sendable {
    /// Names and states Tart lists in a library; throws `libraryUnavailable` when the library cannot be read.
    func machines(inLibrary library: String) async throws -> [String: TartMachineState]
    func spec(of id: ManualMachineID) async throws -> GuestSpec
    /// Running `tart run` guests, by library and name, and running guests outside Tart.
    func runningGuests() async -> (tart: [ManualMachineID], other: [RunningGuest])
    func clone(_ source: String, as id: ManualMachineID) async throws
    /// Starts the guest with its window and without clipboard sharing. A launched process is not yet a running guest.
    func launch(_ id: ManualMachineID) async throws -> ManualLaunch
    /// Asks the guest's own system to shut down. Never stops the virtual machine itself.
    func requestShutdown(_ id: ManualMachineID, os: GuestOS?) async throws
    /// Brings the single window of the guest's running `tart run` forward, or throws when there is not exactly one.
    func bringForward(_ id: ManualMachineID) async throws
}

/// The `tart run` process Tartelet launched for a manual machine.
public protocol ManualLaunch: AnyObject, Sendable {
    /// Its exit status once it has exited, nil while it runs.
    var exitStatus: Int32? { get }
}

public protocol ManualMachineStore: Sendable {
    func load() throws -> ManualMachineList
    func save(_ list: ManualMachineList) throws
}

public protocol ManualMachineAdmission: AnyObject, Sendable {
    /// One fresh capacity check: a claim when the guest fits now, otherwise `CapacityRefusal`. Never waits.
    func admitNow(slot: String, template: String) async throws -> AdmissionClaim
    /// The same check for a guest outside Tart, whose size is given instead of read from a template.
    func admitNow(slot: String, spec: GuestSpec) async throws -> AdmissionClaim
    func release(_ claim: AdmissionClaim) async
}

private struct LauncherClaim {
    var claim: AdmissionClaim
    var guestsBefore: Int
    var releaseAfter: ContinuousClock.Instant
}

public enum ManualShutdownOutcome: Equatable, Sendable {
    case stopped
    /// The request was delivered but the guest is still running; its work is untouched.
    case stillRunning
}

/// Persistent machines beside the runner pools. They are never cloned from, recycled or stopped by the
/// runner fleets, and the app keeps only references to them.
@MainActor
@Observable
public final class ManualMachines {
    public private(set) var machines: [ManualMachine] = []
    /// Running guests outside Tart, such as QEMU desktops; shown read-only.
    public private(set) var otherGuests: [RunningGuest] = []
    /// Why the saved list could not be read or written. While set, nothing is saved, so the file is never overwritten.
    public private(set) var storeProblem: String?

    /// Directories of referenced machines and of guests this app started that still run, so runner history
    /// never mistakes one for a runner clone, even after its reference was removed.
    public var directories: [String] {
        Array(Set(list.references.map(\.id.directory)).union(launched.map(\.directory))).sorted()
    }

    /// Names of every referenced machine in the selected library, whatever its owner. A runner pool must never
    /// clone to one of these names, because a pool deletes its clones by name.
    public var protectedNamesInSelectedLibrary: Set<String> {
        let selected = selectedLibrary()
        return Set(list.references.filter { ManualMachineID.isSameLibrary($0.id.library, selected) }.map(\.id.name))
            .union(launched.filter { ManualMachineID.isSameLibrary($0.library, selected) }.map(\.name))
    }

    /// Persistent copies in the selected library, which runner pools must not offer as templates.
    public var copyNamesInSelectedLibrary: Set<String> {
        let selected = selectedLibrary()
        return Set(list.references.filter { $0.ownership == .persistentCopy && ManualMachineID.isSameLibrary($0.id.library, selected) }.map(\.id.name))
    }

    public let selectedLibrary: () -> String
    private let host: ManualMachineHost
    private let store: ManualMachineStore
    private let admission: ManualMachineAdmission
    private let reservedNames: () -> Set<String>
    private let shutdownTimeout: Duration
    private let startTimeout: Duration
    private let pollInterval: Duration
    private let launcherHost: LauncherHost?
    private let launcherStore: LauncherMachineStore?
    private let statusTimeout: Duration
    private let launcherSettle: Duration
    private var launchers: [LauncherMachine] = []
    /// The running guests that launcher VMs declare as their own, by their guest name.
    private var launcherGuests: [String: RunningGuest] = [:]
    /// A launcher start's reservation outlives the start until its guest shows in the host's inventory, so the
    /// seconds between "running" and a visible QEMU process are not counted as free.
    private var launcherClaims: [ManualMachineID: LauncherClaim] = [:]
    private var list: ManualMachineList
    private var transitions: [ManualMachineID: ManualMachineState] = [:]
    /// Launches that outlived the start's wait: their reservation is kept until Tart reports them running or they exit.
    private var pending: [ManualMachineID: (claim: AdmissionClaim, launch: ManualLaunch)] = [:]
    private var launched: Set<ManualMachineID> = []

    public init(
        host: ManualMachineHost,
        store: ManualMachineStore,
        admission: ManualMachineAdmission,
        selectedLibrary: @escaping () -> String,
        reservedNames: @escaping () -> Set<String>,
        shutdownTimeout: Duration = .seconds(120),
        startTimeout: Duration = .seconds(60),
        pollInterval: Duration = .seconds(2),
        launcherHost: LauncherHost? = nil,
        launcherStore: LauncherMachineStore? = nil,
        statusTimeout: Duration = .seconds(15),
        launcherSettle: Duration = .seconds(30)
    ) {
        self.host = host
        self.store = store
        self.admission = admission
        self.selectedLibrary = selectedLibrary
        self.reservedNames = reservedNames
        self.shutdownTimeout = shutdownTimeout
        self.startTimeout = startTimeout
        self.pollInterval = pollInterval
        self.launcherHost = launcherHost
        self.launcherStore = launcherStore
        self.statusTimeout = statusTimeout
        self.launcherSettle = launcherSettle
        do {
            list = try store.load()
        } catch {
            list = ManualMachineList()
            storeProblem = "The saved list of manual VMs could not be read (\(error.localizedDescription)). It is left as it is and nothing is saved until it is fixed."
        }
        do {
            launchers = try launcherStore?.load() ?? []
        } catch {
            storeProblem = "The saved launcher VMs could not be read (\(error.localizedDescription)). "
                + "They are left as they are and nothing is saved until they are fixed."
        }
    }

    public func machine(_ id: ManualMachineID) -> ManualMachine? {
        machines.first { $0.id == id }
    }

    /// Reads every referenced library and adds running guests found in other libraries. Read-only towards Tart.
    public func refresh() async {
        let running = await host.runningGuests()
        let declared = Set(launchers.compactMap(\.guestName))
        launcherGuests = Dictionary(
            running.other.compactMap { guest in guest.displayName.flatMap { declared.contains($0) ? ($0, guest) : nil } },
            uniquingKeysWith: { first, _ in first }
        )
        otherGuests = running.other.filter { $0.displayName.map(declared.contains) != true }
        let selected = selectedLibrary()
        let reserved = reservedNames()
        let known = Set(list.references.map(\.id))
        let dismissed = Set(list.dismissed)
        let discovered = running.tart.filter { id in
            !ManualMachineID.isSameLibrary(id.library, selected) && !known.contains(id) && !dismissed.contains(id) && !reserved.contains(id.name)
        }
        if !discovered.isEmpty {
            list.references += discovered.map { ManualMachineReference(id: $0, ownership: .external) }
            persist()
        }
        await readStates()
    }

    /// Names and states in a library, for choosing a machine to reference.
    public func machines(inLibrary library: String) async throws -> [String: TartMachineState] {
        try await host.machines(inLibrary: ManualMachineID.standardized(library))
    }

    /// Stopped machines of the selected library that may be copied: no persistent copy and no runner template or clone.
    public func copySources() async -> [String] {
        let library = ManualMachineID.standardized(selectedLibrary())
        let states = (try? await host.machines(inLibrary: library)) ?? [:]
        return states.filter { $0.value == .stopped && sourceProblem($0.key) == nil }.keys.sorted()
    }

    public func addReference(library: String, name: String) async throws {
        try requireWritableStore()
        let id = ManualMachineID(library: library, name: name)
        let names = try await host.machines(inLibrary: id.library)
        guard names[name] != nil else {
            throw ManualMachineError.unavailable("Tart lists no machine named \(name) in that library")
        }
        guard !ManualMachineID.isSameLibrary(id.library, selectedLibrary()) || !isRunnerClone(name) && !reservedNames().contains(name) else {
            throw ManualMachineError.invalidName("\(name) is a runner template or runner clone name")
        }
        try await adopt(ManualMachineReference(id: id, ownership: .external))
    }

    /// Clones a stopped machine of the selected library into a new stopped machine. The source is only read.
    public func createCopy(of source: String, named name: String) async throws {
        try requireWritableStore()
        let library = ManualMachineID.standardized(selectedLibrary())
        let states = try await host.machines(inLibrary: library)
        guard states[source] == .stopped else {
            throw ManualMachineError.unqualifiedSource("Only a stopped machine in the selected library can be copied")
        }
        if let problem = sourceProblem(source) {
            throw ManualMachineError.unqualifiedSource(problem)
        }
        if let problem = ManualMachineName.problem(name, existing: Set(states.keys), reserved: reservedNames()) {
            throw ManualMachineError.invalidName(problem)
        }
        let id = ManualMachineID(library: library, name: name)
        try await host.clone(source, as: id)
        try await adopt(ManualMachineReference(id: id, ownership: .persistentCopy))
    }

    /// Starts a persistent copy after one fresh capacity check and waits, bounded, until Tart reports it running.
    /// A launch that exits first, or never runs, ends as a failure with its reservation released.
    public func start(_ id: ManualMachineID) async throws {
        try requireAvailable(.start, id)
        if let launcher = launcher(id) {
            return try await startLauncher(launcher)
        }
        // Marked before the first suspension, so a second Start cannot pass the check while this one awaits.
        transitions[id] = .starting
        update(id) { $0.state = .starting }
        let claim: AdmissionClaim
        let launch: ManualLaunch
        do {
            claim = try await admission.admitNow(slot: id.name, template: id.name)
            do {
                launch = try await host.launch(id)
            } catch {
                await admission.release(claim)
                throw error
            }
        } catch {
            transitions[id] = nil
            await readStates()
            throw error
        }
        launched.insert(id)
        let deadline = ContinuousClock.now + startTimeout
        while true {
            if (try? await host.machines(inLibrary: id.library))?[id.name] == .running {
                await admission.release(claim)
                transitions[id] = nil
                await readStates()
                return
            }
            if let status = launch.exitStatus {
                await admission.release(claim)
                launched.remove(id)
                transitions[id] = nil
                await readStates()
                throw ManualMachineError.startFailed("Tart exited with status \(status) before \(id.name) was running. Nothing is running; Start checks capacity again.")
            }
            guard ContinuousClock.now < deadline else {
                pending[id] = (claim, launch)
                transitions[id] = nil
                throw ManualMachineError.startFailed("Tart has not reported \(id.name) running yet. Its capacity stays reserved until it runs or Tart exits.")
            }
            try? await Task.sleep(for: pollInterval)
        }
    }

    public func open(_ id: ManualMachineID) async throws {
        try requireAvailable(.open, id)
        try await host.bringForward(id)
    }

    /// Asks the guest to shut down and waits for it. On refusal or timeout the guest keeps running untouched.
    @discardableResult
    public func requestShutdown(_ id: ManualMachineID) async throws -> ManualShutdownOutcome {
        try requireAvailable(.shutDown, id)
        if let launcher = launcher(id) {
            return try await stopLauncher(launcher)
        }
        do {
            try await host.requestShutdown(id, os: machine(id)?.spec?.os)
        } catch {
            throw ManualMachineError.shutdownNotAccepted(error.localizedDescription)
        }
        transitions[id] = .stopping
        update(id) { $0.state = .stopping }
        let deadline = ContinuousClock.now + shutdownTimeout
        while ContinuousClock.now < deadline {
            try? await Task.sleep(for: pollInterval)
            if (try? await host.machines(inLibrary: id.library))?[id.name] == .stopped {
                break
            }
        }
        transitions[id] = nil
        await readStates()
        return machine(id)?.state == .stopped ? .stopped : .stillRunning
    }

    /// Adds a VM that another tool starts and stops. Nothing is run: the commands are only saved.
    public func addLauncher(_ machine: LauncherMachine) async throws {
        try requireWritableStore()
        guard launcherHost != nil, launcherStore != nil else {
            throw ManualMachineError.unavailable("This build cannot run launcher commands")
        }
        if let problem = machine.problem(existing: Set(launchers.map(\.name)), reserved: reservedNames()) {
            throw ManualMachineError.invalidName(problem)
        }
        launchers.append(machine)
        persistLaunchers()
        await readStates()
    }

    /// Forgets the reference. The machine, its disk and its controller are left exactly as they are.
    public func remove(_ id: ManualMachineID) {
        if id.isLauncher {
            launchers.removeAll { $0.id == id }
            machines.removeAll { $0.id == id }
            persistLaunchers()
            return
        }
        list.references.removeAll { $0.id == id }
        if !list.dismissed.contains(id) {
            list.dismissed.append(id)
        }
        machines.removeAll { $0.id == id }
        persist()
    }

    func adopt(_ reference: ManualMachineReference) async throws {
        list.dismissed.removeAll { $0 == reference.id }
        if !list.references.contains(where: { $0.id == reference.id }) {
            list.references.append(reference)
        }
        persist()
        await readStates()
    }
}

private extension ManualMachines {
    func readStates() async {
        let selected = selectedLibrary()
        var states: [String: Result<[String: TartMachineState], Error>] = [:]
        for library in Set(list.references.map(\.id.library) + launched.map(\.library) + pending.keys.map(\.library)) {
            do {
                states[library] = .success(try await host.machines(inLibrary: library))
            } catch {
                states[library] = .failure(error)
            }
        }
        await settlePending(states)
        for id in launched where (try? states[id.library]?.get())?[id.name] == .stopped && pending[id] == nil {
            launched.remove(id)
        }
        var result: [ManualMachine] = []
        for reference in list.references {
            let id = reference.id
            var state: ManualMachineState
            switch states[id.library] {
            case let .success(names):
                state = names[id.name].map(ManualMachineState.init) ?? .missing
            case .failure(ManualMachineError.libraryUnavailable), nil:
                state = .libraryUnavailable
            case let .failure(error):
                state = .unknown(error.localizedDescription)
            }
            if let transition = transitions[id] ?? (pending[id] != nil ? .starting : nil) {
                state = transition
            }
            let previous = machine(id)?.spec
            let spec = state == .missing || state == .libraryUnavailable ? previous : (try? await host.spec(of: id)) ?? previous
            result.append(ManualMachine(
                id: id, ownership: reference.ownership, state: state, spec: spec,
                isInSelectedLibrary: ManualMachineID.isSameLibrary(id.library, selected)
            ))
        }
        let launcherStates = await readLauncherStates()
        await settleLauncherClaims(launcherStates)
        for launcher in launchers {
            let state = transitions[launcher.id] ?? launcherStates[launcher.id] ?? .unknown("not read yet")
            let spec = launcher.guestName.flatMap { launcherGuests[$0]?.spec } ?? launcher.spec
            result.append(ManualMachine(
                id: launcher.id, ownership: .launcher, state: state, spec: spec, isInSelectedLibrary: true
            ))
        }
        machines = result.sorted { $0.id < $1.id }
    }

    func launcher(_ id: ManualMachineID) -> LauncherMachine? {
        id.isLauncher ? launchers.first { $0.id == id } : nil
    }

    func launcherState(_ launcher: LauncherMachine) async -> ManualMachineState {
        guard let launcherHost else {
            return .unknown("this build cannot run launcher commands")
        }
        return await Self.readState(of: launcher, host: launcherHost, timeout: statusTimeout)
    }

    nonisolated static func readState(
        of launcher: LauncherMachine, host: LauncherHost, timeout: Duration
    ) async -> ManualMachineState {
        do {
            let result = try await host.run(launcher.statusCommand, timeout: timeout)
            return LauncherStatus.state(exitStatus: result.exitStatus, output: result.output)
        } catch LauncherCommandError.timedOut {
            return .unknown("its status command did not answer within \(timeout.components.seconds) s")
        } catch {
            return .unknown(error.localizedDescription)
        }
    }

    func readLauncherStates() async -> [ManualMachineID: ManualMachineState] {
        guard let launcherHost else {
            return [:]
        }
        let timeout = statusTimeout
        return await withTaskGroup(of: (ManualMachineID, ManualMachineState).self) { group in
            for launcher in launchers {
                group.addTask {
                    (launcher.id, await Self.readState(of: launcher, host: launcherHost, timeout: timeout))
                }
            }
            var states: [ManualMachineID: ManualMachineState] = [:]
            for await (id, state) in group {
                states[id] = state
            }
            return states
        }
    }

    /// Frees a launcher start's reservation once its guest is counted by the host's own inventory, or once it has
    /// had time to appear there.
    func settleLauncherClaims(_ states: [ManualMachineID: ManualMachineState]) async {
        guard !launcherClaims.isEmpty else {
            return
        }
        let visible = await host.runningGuests().other
        for (id, entry) in launcherClaims {
            // A VM that names its guest is counted once that guest runs; one that does not, once any guest has appeared.
            let appeared: Bool
            if let name = launcher(id)?.guestName {
                appeared = visible.contains { $0.displayName == name }
            } else {
                appeared = visible.count > entry.guestsBefore
            }
            let isCounted = states[id] == .running && appeared
            guard isCounted || ContinuousClock.now >= entry.releaseAfter else {
                continue
            }
            launcherClaims[id] = nil
            await admission.release(entry.claim)
        }
    }

    /// Reserves capacity for the configured size, runs the start command, and waits, bounded, for the status command to
    /// say running. A refusal or a failed command ends with nothing reserved and nothing started by Tartelet.
    func startLauncher(_ launcher: LauncherMachine) async throws {
        let id = launcher.id
        transitions[id] = .starting
        update(id) { $0.state = .starting }
        let claim: AdmissionClaim
        do {
            claim = try await admission.admitNow(slot: launcher.slot, spec: launcher.spec)
        } catch {
            transitions[id] = nil
            await readStates()
            throw error
        }
        let guestsBefore = await host.runningGuests().other.count
        let deadline = ContinuousClock.now + startTimeout
        do {
            let result = try await runLauncherCommand(
                launcher.startCommand, as: "start", for: launcher, timeout: startTimeout
            )
            guard result.exitStatus == 0 else {
                throw ManualMachineError.startFailed(
                    "The start command of \(launcher.name) exited with status \(result.exitStatus)\(result.detail). "
                        + "Nothing was started by Tartelet; Start checks capacity again."
                )
            }
        } catch {
            await admission.release(claim)
            transitions[id] = nil
            await readStates()
            throw error
        }
        launcherClaims[id] = LauncherClaim(
            claim: claim, guestsBefore: guestsBefore, releaseAfter: deadline + launcherSettle
        )
        while true {
            if await launcherState(launcher) == .running {
                transitions[id] = nil
                await readStates()
                return
            }
            guard ContinuousClock.now < deadline else {
                transitions[id] = nil
                await readStates()
                throw ManualMachineError.commandTimedOut(
                    "The start command of \(launcher.name) finished, but its status command has not said "
                        + "running within \(startTimeout.components.seconds) s. Its capacity stays reserved briefly."
                )
            }
            try? await Task.sleep(for: pollInterval)
        }
    }

    /// Runs the stop command and waits until the status command says stopped. The VM's process is never signalled:
    /// when the command fails or the wait ends, the VM keeps running exactly as it was.
    func stopLauncher(_ launcher: LauncherMachine) async throws -> ManualShutdownOutcome {
        let id = launcher.id
        transitions[id] = .stopping
        update(id) { $0.state = .stopping }
        let deadline = ContinuousClock.now + shutdownTimeout
        do {
            let result = try await runLauncherCommand(
                launcher.stopCommand, as: "stop", for: launcher, timeout: shutdownTimeout
            )
            guard result.exitStatus == 0 else {
                throw ManualMachineError.stopFailed(
                    "The stop command of \(launcher.name) exited with status \(result.exitStatus)\(result.detail). "
                        + "Nothing was forced."
                )
            }
        } catch {
            transitions[id] = nil
            await readStates()
            throw error
        }
        var stopped = await launcherState(launcher) == .stopped
        while !stopped, ContinuousClock.now < deadline {
            try? await Task.sleep(for: pollInterval)
            stopped = await launcherState(launcher) == .stopped
        }
        transitions[id] = nil
        await readStates()
        return stopped ? .stopped : .stillRunning
    }

    func runLauncherCommand(
        _ command: String, as role: String, for launcher: LauncherMachine, timeout: Duration
    ) async throws -> LauncherResult {
        guard let launcherHost else {
            throw ManualMachineError.unavailable("This build cannot run launcher commands")
        }
        do {
            return try await launcherHost.run(command, timeout: timeout)
        } catch LauncherCommandError.timedOut {
            throw ManualMachineError.commandTimedOut(
                "The \(role) command of \(launcher.name) did not finish within \(timeout.components.seconds) s and "
                    + "was ended. The VM itself was not touched; check its status."
            )
        } catch {
            throw ManualMachineError.unavailable(
                "The \(role) command of \(launcher.name) could not be run: \(error.localizedDescription)"
            )
        }
    }

    func persistLaunchers() {
        guard storeProblem == nil, let launcherStore else {
            return
        }
        do {
            try launcherStore.save(launchers)
        } catch {
            storeProblem = "The list of launcher VMs could not be saved (\(error.localizedDescription))."
        }
    }

    /// Hands a late launch's count to the inventory once it runs, or frees it once its process exited.
    func settlePending(_ states: [String: Result<[String: TartMachineState], Error>]) async {
        for (id, entry) in pending {
            let isRunning = (try? states[id.library]?.get())?[id.name] == .running
            guard isRunning || entry.launch.exitStatus != nil else {
                continue
            }
            pending[id] = nil
            await admission.release(entry.claim)
            if !isRunning {
                launched.remove(id)
            }
        }
    }

    func sourceProblem(_ source: String) -> String? {
        if copyNamesInSelectedLibrary.contains(source) {
            return "A persistent VM is not used as a template"
        }
        if isRunnerClone(source) {
            return "\(source) is a runner clone and is deleted when its job ends"
        }
        return nil
    }

    func requireAvailable(_ action: ManualMachineAction, _ id: ManualMachineID) throws {
        guard let machine = machine(id) else {
            throw ManualMachineError.unavailable("This machine is not in the list")
        }
        if let reason = machine.unavailableReason(action) {
            throw ManualMachineError.unavailable(reason)
        }
    }

    func requireWritableStore() throws {
        if let storeProblem {
            throw ManualMachineError.unavailable(storeProblem)
        }
    }

    func update(_ id: ManualMachineID, _ change: (inout ManualMachine) -> Void) {
        if let index = machines.firstIndex(where: { $0.id == id }) {
            change(&machines[index])
        }
    }

    func isRunnerClone(_ name: String) -> Bool {
        reservedNames().contains { name.hasPrefix($0 + "-") && Int(name.dropFirst($0.count + 1)) != nil }
    }

    func persist() {
        guard storeProblem == nil else {
            return
        }
        do {
            try store.save(list)
        } catch {
            storeProblem = "The list of manual VMs could not be saved (\(error.localizedDescription))."
        }
    }
}

public extension ManualMachineID {
    /// Two spellings of one folder, such as a symlink or a firmlinked path, are one library.
    static func isSameLibrary(_ lhs: String, _ rhs: String) -> Bool {
        guard lhs != launcherLibrary, rhs != launcherLibrary else {
            return false
        }
        let left = standardized(lhs)
        let right = standardized(rhs)
        if left == right {
            return true
        }
        var a = stat()
        var b = stat()
        guard stat(left, &a) == 0, stat(right, &b) == 0 else {
            return false
        }
        return a.st_dev == b.st_dev && a.st_ino == b.st_ino
    }
}

private extension ManualMachineState {
    init(_ state: TartMachineState) {
        switch state {
        case .running:
            self = .running
        case .stopped:
            self = .stopped
        case .suspended:
            self = .suspended
        }
    }
}
