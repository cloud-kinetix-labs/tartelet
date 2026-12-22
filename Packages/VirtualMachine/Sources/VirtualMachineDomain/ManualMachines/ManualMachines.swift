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
    /// Deletes a Tart machine. Used to remove an orphaned runner clone; never used for a template, copy or manual VM.
    func delete(_ id: ManualMachineID) async throws
    /// Starts the guest with its window and without clipboard sharing. A launched process is not yet a running guest.
    func launch(_ id: ManualMachineID) async throws -> ManualLaunch
    /// Asks the guest's own system to shut down. Never stops the virtual machine itself.
    func requestShutdown(_ id: ManualMachineID, os: GuestOS?) async throws
    /// Brings the single window of the guest's running `tart run` forward, or throws when there is not exactly one.
    func bringForward(_ id: ManualMachineID) async throws
    /// Runs a command inside the guest through Tart's agent and waits for it to end, for at most the command's timeout.
    /// The command runs as given, never through a shell. Throws `GuestCommandError` when it did not run or had no answer.
    func exec(_ id: ManualMachineID, _ command: GuestCommand) async throws -> GuestCommandResult
    /// Copies a file or folder between the host and the guest. Throws `GuestCopyError` when nothing was copied.
    func copy(_ id: ManualMachineID, _ request: GuestCopyRequest) async throws -> GuestCopyResult
    /// The guest's current IP address, as Tart reports it. Throws when Tart has no address yet.
    func ipAddress(of id: ManualMachineID) async throws -> String
    /// What the file system says the library is, so two spellings of one folder (a symlink, a firmlink) share a value.
    /// Nil when it cannot be read in time. The read can block on a volume, so it never runs on the main actor.
    func libraryIdentity(of library: String) async -> String?
    /// True only when the file system says the library folder itself no longer exists. A folder that may be offline, behind
    /// a permission prompt or slow to answer is never reported deleted.
    func libraryWasDeleted(_ library: String) async -> Bool
    /// True only when the library's `vms` folder reads fine and holds no folder for this machine. Tart's list leaving a
    /// machine out is not enough: one flaky list must not drop a saved row.
    func machineWasDeleted(_ id: ManualMachineID) async -> Bool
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
    public internal(set) var otherGuests: [RunningGuest] = []
    /// Tart machines a launcher VM's name claims, found running or saved earlier: listed on the launcher's row only.
    public private(set) var hiddenByLauncher: [HiddenMachine] = []
    /// The running Tart machines the last refresh found under a launcher's claimed name, saved or not.
    var claimedGuests: [ManualMachineID] = []
    /// Why the saved list could not be read or written. While set, nothing is saved, so the file is never overwritten.
    public internal(set) var storeProblem: String?

    /// Directories of referenced machines and of guests this app started that still run, so runner history
    /// never mistakes one for a runner clone, even after its reference was removed.
    public var directories: [String] {
        Array(Set(list.references.map(\.id.directory)).union(launched.map(\.directory))).sorted()
    }

    /// Names of every referenced machine in the selected library, whatever its owner. A runner pool must never
    /// clone to one of these names, because a pool deletes its clones by name.
    public var protectedNamesInSelectedLibrary: Set<String> {
        Set(list.references.filter { mayBeSelectedLibrary($0.id.library) }.map(\.id.name))
            .union(launched.filter { mayBeSelectedLibrary($0.library) }.map(\.name))
    }

    /// Persistent copies in the selected library, which runner pools must not offer as templates.
    public var copyNamesInSelectedLibrary: Set<String> {
        Set(list.references.filter { $0.ownership == .persistentCopy && mayBeSelectedLibrary($0.id.library) }.map(\.id.name))
    }

    public let selectedLibrary: () -> String
    /// Called when Tartelet asks a manual VM to shut down, so slots can tell that stop from a guest that stopped on its own.
    public var onShutdownRequested: (@MainActor (ManualMachineID) -> Void)?
    /// Called when that shutdown request is refused, so a later unexpected stop can still be restarted.
    public var onShutdownRefused: (@MainActor (ManualMachineID) -> Void)?
    /// Runner template and clone names the selected library must not reuse.
    public var reservedTemplateNames: Set<String> {
        reservedNames()
    }
    let host: ManualMachineHost
    private let store: ManualMachineStore
    let admission: ManualMachineAdmission
    let reservedNames: () -> Set<String>
    let shutdownTimeout: Duration
    let startTimeout: Duration
    public let pollInterval: Duration
    let launcherHost: LauncherHost?
    let launcherStore: LauncherMachineStore?
    let protectionStore: ManualMachineProtectionStore?
    let statusTimeout: Duration
    let launcherSettle: Duration
    var launchers: [LauncherMachine] = []
    var protectedNames: Set<String> = []
    /// Every guest outside Tart the last refresh found, before launcher VMs claim theirs.
    var runningOtherGuests: [RunningGuest] = []
    /// The running guest each launcher VM owns; see `claimGuests`.
    var launcherGuests: [ManualMachineID: RunningGuest] = [:]
    /// The process each running launcher VM's status line names as its own.
    var launcherProcessIDs: [ManualMachineID: Int32] = [:]
    /// A launcher start's reservation outlives the start until its guest shows in the host's inventory, so the
    /// seconds between "running" and a visible QEMU process are not counted as free.
    var launcherClaims: [ManualMachineID: LauncherClaim] = [:]
    private var list: ManualMachineList
    /// Saved references, for a read that must not refresh or persist.
    var savedReferences: [ManualMachineReference] { list.references }
    var transitions: [ManualMachineID: ManualMachineState] = [:]
    /// What the host said each library is, by standardized path; see `isSameLibrary`.
    var libraryIdentities: [String: String] = [:]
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
        protectionStore: ManualMachineProtectionStore? = nil,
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
        self.protectionStore = protectionStore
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
        loadProtection()
    }

    public func machine(_ id: ManualMachineID) -> ManualMachine? {
        machines.first { $0.id == id }
    }

    /// The saved rows a name can refer to, even before discovery or while their libraries are offline.
    public func listedReferences(named name: String) -> [ManualMachineReference] {
        let claimed = launchers.contains { $0.tartGuestName == name }
        var matches = savedReferences.filter { $0.id.name == name && ($0.ownership != .external || !claimed) }
        if let launcher = launcherNamed(name) {
            matches.append(ManualMachineReference(id: launcher.id, ownership: .launcher))
        }
        return matches
    }

    /// Re-reads the state of machines already on the list. It does not discover guests.
    /// When `savingGone` is false, a machine Tart no longer has stays on the saved list.
    public func refreshListed(savingGone: Bool = true) async {
        await readStates(savingGone: savingGone)
    }

    /// Reads every referenced library and adds running guests found in other libraries. Read-only towards Tart.
    public func refresh() async {
        let running = await host.runningGuests()
        await readLibraryIdentities(librariesInUse().union(running.tart.map(\.library)), onlyMissing: false)
        runningOtherGuests = running.other
        claimGuests()
        let reserved = reservedNames()
        let known = Set(list.references.map(\.id))
        let dismissed = Set(list.dismissed)
        let launcherTartGuests = Set(launchers.map(\.tartGuestName))
        claimedGuests = running.tart.filter {
            launcherTartGuests.contains($0.name) && !mayBeSelectedLibrary($0.library) && !Self.isTemporary($0.library)
        }
        let discovered = running.tart.filter { id in
            !mayBeSelectedLibrary(id.library) && !known.contains(id) && !dismissed.contains(id) && !reserved.contains(id.name)
                && !Self.isTemporary(id.library) && !launcherTartGuests.contains(id.name)
        }
        if !discovered.isEmpty {
            list.references += discovered.map { ManualMachineReference(id: $0, ownership: .external) }
            persist()
        }
        await readStates()
    }

    /// A guest in a temporary folder, such as a test's stand-in or a scratch library, is gone with the folder, so it never
    /// earns a saved row. Adding one by hand still works.
    static func isTemporary(_ library: String) -> Bool {
        let temporary = ManualMachineID.standardized(FileManager.default.temporaryDirectory.path(percentEncoded: false))
        let roots = [temporary, "/tmp"].flatMap { [$0, "/private" + $0] }
        return roots.contains { library.hasPrefix($0 + "/") }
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

    public func addReference(library: String, name: String, dryRun: Bool = false) async throws {
        try requireWritableStore()
        if launchers.contains(where: { $0.tartGuestName == name }) {
            throw ManualMachineError.unavailable("\(name) is the Tart machine of a launcher VM and is shown on that VM's row")
        }
        let id = ManualMachineID(library: library, name: name)
        let names = try await host.machines(inLibrary: id.library)
        guard names[name] != nil else {
            throw ManualMachineError.unavailable("Tart lists no machine named \(name) in that library")
        }
        await readLibraryIdentities([id.library], onlyMissing: true)
        guard !mayBeSelectedLibrary(id.library) || !isRunnerClone(name) && !reservedNames().contains(name) else {
            throw ManualMachineError.invalidName("\(name) is a runner template or runner clone name")
        }
        guard !dryRun else {
            return
        }
        try await adopt(ManualMachineReference(id: id, ownership: .external))
    }

    /// Clones a stopped machine of the selected library into a new stopped machine. The source is only read.
    public func createCopy(of source: String, named name: String, dryRun: Bool = false) async throws {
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
        guard !dryRun else {
            return
        }
        let id = ManualMachineID(library: library, name: name)
        try await host.clone(source, as: id)
        try await adopt(ManualMachineReference(id: id, ownership: .persistentCopy))
    }

    /// Starts a persistent copy after one fresh capacity check and waits, bounded, until Tart reports it running.
    /// A launch that exits first, or never runs, ends as a failure with its reservation released.
    /// `abandoned` says whether whoever asked has stopped waiting, such as a command that timed out. It is read before
    /// the capacity check and again before the guest is launched, and an abandoned start ends there with
    /// `CancellationError` and nothing reserved; once the guest is launched the start runs to its end.
    public func start(_ id: ManualMachineID, abandoned: () -> Bool = { false }) async throws {
        try requireAvailable(.start, id)
        guard !abandoned() else {
            throw CancellationError()
        }
        if let launcher = launcher(id) {
            return try await startLauncher(launcher, abandoned: abandoned)
        }
        // Marked before the first suspension, so a second Start cannot pass the check while this one awaits.
        transitions[id] = .starting
        update(id) { $0.state = .starting }
        let claim: AdmissionClaim
        let launch: ManualLaunch
        do {
            claim = try await admission.admitNow(slot: id.name, template: id.name)
            if abandoned() {
                await admission.release(claim)
                throw CancellationError()
            }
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
        onShutdownRequested?(id)
        if let launcher = launcher(id) {
            do {
                return try await stopLauncher(launcher)
            } catch {
                onShutdownRefused?(id)
                throw error
            }
        }
        do {
            try await host.requestShutdown(id, os: machine(id)?.spec?.os)
        } catch {
            onShutdownRefused?(id)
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

    /// Forgets the reference. The machine, its disk and its controller are left exactly as they are.
    /// A protected name is left on the list.
    public func remove(_ id: ManualMachineID) {
        guard !isProtected(id.name) else {
            return
        }
        if id.isLauncher {
            launchers.removeAll { $0.id == id }
            machines.removeAll { $0.id == id }
            hiddenByLauncher.removeAll { $0.launcher == id.name }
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

extension ManualMachines {
    func readStates(savingGone: Bool = true) async {
        await readLibraryIdentities(librariesInUse(), onlyMissing: true)
        // A reference added while the libraries are read has no state in this snapshot, so it is never judged gone by it.
        let knownBefore = Set(list.references.map(\.id))
        var gone: Set<ManualMachineID> = []
        var states: [String: Result<[String: TartMachineState], Error>] = [:]
        for library in Set(list.references.map(\.id.library) + launched.map(\.library) + pending.keys.map(\.library)) {
            do {
                states[library] = .success(try await host.machines(inLibrary: library))
            } catch {
                states[library] = .failure(error)
            }
        }
        await settlePending(states)
        for id in launched where (try? states[id.library]?.get())?[id.name] == .stopped && pending[id] == nil && transitions[id] == nil {
            launched.remove(id)
        }
        var result: [ManualMachine] = []
        // A Tart machine a launcher VM runs is that VM's row. A reference saved for it earlier, such as one discovered while
        // it ran, stays in the file but is not listed beside the launcher, and is listed again if the launcher goes.
        let launcherTartGuests = Set(launchers.map(\.tartGuestName))
        let hiddenReferences = list.references.filter { $0.ownership == .external && launcherTartGuests.contains($0.id.name) }.map { reference in
            (id: reference.id, isRunning: (try? states[reference.id.library]?.get())?[reference.id.name] == .running)
        }
        for reference in list.references where reference.ownership != .external || !launcherTartGuests.contains(reference.id.name) {
            let id = reference.id
            var state: ManualMachineState
            var isGone = false
            switch states[id.library] {
            case let .success(names):
                state = names[id.name].map(ManualMachineState.init) ?? .missing
                isGone = state == .missing ? await host.machineWasDeleted(id) : false
            case .failure(ManualMachineError.libraryUnavailable):
                state = .libraryUnavailable
                isGone = await host.libraryWasDeleted(id.library)
            case nil:
                state = .libraryUnavailable
            case let .failure(error):
                state = .unknown(error.localizedDescription)
            }
            if isGone, knownBefore.contains(id), transitions[id] == nil, pending[id] == nil, !launched.contains(id) {
                gone.insert(id)
                continue
            }
            if let transition = transitions[id] ?? (pending[id] != nil ? .starting : nil) {
                state = transition
            }
            let previous = machine(id)?.spec
            let spec = state == .missing || state == .libraryUnavailable ? previous : (try? await host.spec(of: id)) ?? previous
            result.append(ManualMachine(
                id: id, ownership: reference.ownership, state: state, spec: spec,
                isInSelectedLibrary: isSameLibrary(id.library, selectedLibrary()),
                isProtected: protectedNames.contains(id.name)
            ))
        }
        if savingGone, !gone.isEmpty {
            list.references.removeAll { gone.contains($0.id) }
            persist()
        }
        let launcherStates = await readLauncherStates()
        claimGuests()
        await settleLauncherClaims(launcherStates)
        hiddenByLauncher = HiddenMachine.find(
            runningGuests: claimedGuests, references: hiddenReferences, launchers: launchers,
            states: Dictionary(
                launchers.map { ($0.id, transitions[$0.id] ?? launcherStates[$0.id] ?? .unknown("not read yet")) },
                uniquingKeysWith: { first, _ in first }
            ),
            isSameLibrary: { [self] in isSameLibrary($0, $1) }
        )
        for launcher in launchers {
            let state = transitions[launcher.id] ?? launcherStates[launcher.id] ?? .unknown("not read yet")
            let spec = launcherGuests[launcher.id]?.spec ?? launcher.spec
            result.append(ManualMachine(
                id: launcher.id, ownership: .launcher, state: state, spec: spec, isInSelectedLibrary: true,
                isProtected: protectedNames.contains(launcher.name)
            ))
        }
        machines = result.sorted { $0.id < $1.id }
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

    func librariesInUse() -> Set<String> {
        Set(list.references.map(\.id.library) + launched.map(\.library) + pending.keys.map(\.library))
            .union([ManualMachineID.standardized(selectedLibrary())])
    }

    /// Looks every library up on the host, off the main actor and bounded, so no file system call of ours waits on a
    /// volume. A library the host cannot resolve in time keeps no identity.
    func readLibraryIdentities(_ libraries: Set<String>, onlyMissing: Bool) async {
        let wanted = libraries.filter { $0 != ManualMachineID.launcherLibrary && (!onlyMissing || libraryIdentities[$0] == nil) }
        guard !wanted.isEmpty else {
            return
        }
        let host = host
        let identities = await withTaskGroup(of: (String, String?).self) { group in
            for library in wanted {
                group.addTask { (library, await host.libraryIdentity(of: library)) }
            }
            var result: [String: String?] = [:]
            for await (library, identity) in group {
                result[library] = identity
            }
            return result
        }
        for (library, identity) in identities {
            libraryIdentities[library] = identity
        }
    }

    /// Two spellings of one folder, such as a symlink or a firmlinked path, are one library. Reads nothing from disk:
    /// the identities were read by `refresh`.
    func isSameLibrary(_ lhs: String, _ rhs: String) -> Bool {
        guard lhs != ManualMachineID.launcherLibrary, rhs != ManualMachineID.launcherLibrary else {
            return false
        }
        let left = ManualMachineID.standardized(lhs)
        let right = ManualMachineID.standardized(rhs)
        if left == right {
            return true
        }
        guard let leftIdentity = libraryIdentities[left], let rightIdentity = libraryIdentities[right] else {
            return false
        }
        return leftIdentity == rightIdentity
    }

    /// For the places where wrongly saying "another library" is the costly mistake, such as a runner pool cloning over
    /// a manual VM's name: a library whose identity is not known counts as the selected one.
    func mayBeSelectedLibrary(_ library: String) -> Bool {
        guard library != ManualMachineID.launcherLibrary else {
            return false
        }
        let selected = ManualMachineID.standardized(selectedLibrary())
        let candidate = ManualMachineID.standardized(library)
        guard candidate != selected else {
            return true
        }
        guard let candidateIdentity = libraryIdentities[candidate], let selectedIdentity = libraryIdentities[selected] else {
            return true
        }
        return candidateIdentity == selectedIdentity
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

    /// What is true now comes from the transitions this object holds, not from the listed row: a refresh that began
    /// before a start can write the row back as stopped after it.
    func requireAvailable(_ action: ManualMachineAction, _ id: ManualMachineID) throws {
        guard let machine = machine(id) else {
            throw ManualMachineError.unavailable("This machine is not in the list")
        }
        if action != .open, let busy = inProgressReason(id) {
            throw ManualMachineError.inProgress(busy)
        }
        if let reason = machine.unavailableReason(action) {
            throw ManualMachineError.unavailable(reason)
        }
        if action == .start, launcherClaims[id] != nil {
            throw ManualMachineError.inProgress(
                "An earlier start has not been seen running yet and still holds its capacity. Check its status before starting it again."
            )
        }
    }

    private func inProgressReason(_ id: ManualMachineID) -> String? {
        switch transitions[id] ?? (pending[id] != nil ? .starting : nil) {
        case .starting:
            "It is already starting. A second Start would launch it twice; wait until it runs."
        case .stopping:
            "A shutdown was already requested and is still in progress."
        default:
            nil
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

extension ManualMachineState {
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
