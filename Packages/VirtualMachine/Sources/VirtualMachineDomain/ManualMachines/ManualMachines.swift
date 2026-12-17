import Foundation
import Observation

public protocol ManualMachineHost: AnyObject, Sendable {
    /// Names and states Tart lists in a library; throws `libraryUnavailable` when the library cannot be read.
    func machines(inLibrary library: String) async throws -> [String: TartMachineState]
    func spec(of id: ManualMachineID) async throws -> GuestSpec
    /// Running `tart run` guests, by library and name, and running guests outside Tart.
    func runningGuests() async -> (tart: [ManualMachineID], other: [RunningGuest])
    func clone(_ source: String, as id: ManualMachineID) async throws
    /// Starts the guest with its window and without clipboard sharing, and returns once it was launched.
    func launch(_ id: ManualMachineID) async throws
    /// Asks the guest's own system to shut down. Never stops the virtual machine itself.
    func requestShutdown(_ id: ManualMachineID, os: GuestOS?) async throws
    /// Brings the single window of the guest's running `tart run` forward, or throws when there is not exactly one.
    func bringForward(_ id: ManualMachineID) async throws
}

public protocol ManualMachineStore: Sendable {
    func load() throws -> ManualMachineList
    func save(_ list: ManualMachineList) throws
}

public protocol ManualMachineAdmission: AnyObject, Sendable {
    /// One fresh capacity check: a claim when the guest fits now, otherwise `CapacityRefusal`. Never waits.
    func admitNow(slot: String, template: String) async throws -> AdmissionClaim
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
    public private(set) var otherGuests: [RunningGuest] = []

    /// Directories of every referenced machine, so runner history never mistakes one for a runner clone.
    public var directories: [String] {
        list.references.map(\.id.directory)
    }

    /// Persistent copies in the selected library, which runner pools must not offer as templates.
    public var copyNamesInSelectedLibrary: Set<String> {
        let library = ManualMachineID.standardized(selectedLibrary())
        return Set(list.references.filter { $0.ownership == .persistentCopy && $0.id.library == library }.map(\.id.name))
    }

    public let selectedLibrary: () -> String
    private let host: ManualMachineHost
    private let store: ManualMachineStore
    private let admission: ManualMachineAdmission
    private let reservedNames: () -> Set<String>
    private let shutdownTimeout: Duration
    private let pollInterval: Duration
    private var list: ManualMachineList
    private var transitions: [ManualMachineID: ManualMachineState] = [:]
    private var claims: [ManualMachineID: AdmissionClaim] = [:]

    public init(
        host: ManualMachineHost,
        store: ManualMachineStore,
        admission: ManualMachineAdmission,
        selectedLibrary: @escaping () -> String,
        reservedNames: @escaping () -> Set<String>,
        shutdownTimeout: Duration = .seconds(120),
        pollInterval: Duration = .seconds(2)
    ) {
        self.host = host
        self.store = store
        self.admission = admission
        self.selectedLibrary = selectedLibrary
        self.reservedNames = reservedNames
        self.shutdownTimeout = shutdownTimeout
        self.pollInterval = pollInterval
        list = (try? store.load()) ?? ManualMachineList()
    }

    public func machine(_ id: ManualMachineID) -> ManualMachine? {
        machines.first { $0.id == id }
    }

    /// Reads every referenced library and adds running guests found in other libraries. Read-only towards Tart.
    public func refresh() async {
        let running = await host.runningGuests()
        otherGuests = running.other
        let selected = ManualMachineID.standardized(selectedLibrary())
        let reserved = reservedNames()
        let known = Set(list.references.map(\.id))
        let dismissed = Set(list.dismissed)
        let discovered = running.tart.filter { id in
            id.library != selected && !known.contains(id) && !dismissed.contains(id) && !reserved.contains(id.name)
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
        let copies = Set(list.references.filter { $0.ownership == .persistentCopy && $0.id.library == library }.map(\.id.name))
        let states = (try? await host.machines(inLibrary: library)) ?? [:]
        return states.filter { $0.value == .stopped && !copies.contains($0.key) && !isRunnerClone($0.key) }.keys.sorted()
    }

    public func addReference(library: String, name: String) async throws {
        let id = ManualMachineID(library: library, name: name)
        let names = try await host.machines(inLibrary: id.library)
        guard names[name] != nil else {
            throw ManualMachineError.unavailable("Tart lists no machine named \(name) in that library")
        }
        guard id.library != ManualMachineID.standardized(selectedLibrary()) || !isRunnerName(name) else {
            throw ManualMachineError.invalidName("\(name) is a runner template or runner clone name")
        }
        try await adopt(ManualMachineReference(id: id, ownership: .external))
    }

    /// Clones a stopped machine of the selected library into a new stopped machine. The source is only read.
    public func createCopy(of source: String, named name: String) async throws {
        let library = ManualMachineID.standardized(selectedLibrary())
        let states = try await host.machines(inLibrary: library)
        guard states[source] == .stopped else {
            throw ManualMachineError.unqualifiedSource("Only a stopped machine in the selected library can be copied")
        }
        guard !list.references.contains(where: { $0.id == ManualMachineID(library: library, name: source) && $0.ownership == .persistentCopy }) else {
            throw ManualMachineError.unqualifiedSource("A persistent machine is not used as a template")
        }
        if let problem = ManualMachineName.problem(name, existing: Set(states.keys), reserved: reservedNames()) {
            throw ManualMachineError.invalidName(problem)
        }
        let id = ManualMachineID(library: library, name: name)
        try await host.clone(source, as: id)
        try await adopt(ManualMachineReference(id: id, ownership: .persistentCopy))
    }

    /// Starts a persistent copy after one fresh capacity check. Its reservation lasts until the guest is seen running,
    /// from then on the host inventory counts it.
    public func start(_ id: ManualMachineID) async throws {
        try requireAvailable(.start, id)
        let claim = try await admission.admitNow(slot: id.name, template: id.name)
        do {
            try await host.launch(id)
        } catch {
            await admission.release(claim)
            throw error
        }
        claims[id] = claim
        transitions[id] = .starting
        update(id) { $0.state = .starting }
    }

    public func open(_ id: ManualMachineID) async throws {
        try requireAvailable(.open, id)
        try await host.bringForward(id)
    }

    /// Asks the guest to shut down and waits for it. On refusal or timeout the guest keeps running untouched.
    @discardableResult
    public func requestShutdown(_ id: ManualMachineID) async throws -> ManualShutdownOutcome {
        try requireAvailable(.shutDown, id)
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

    /// Forgets the reference. The machine, its disk and its controller are left exactly as they are.
    public func remove(_ id: ManualMachineID) {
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
        let selected = ManualMachineID.standardized(selectedLibrary())
        var states: [String: Result<[String: TartMachineState], Error>] = [:]
        for library in Set(list.references.map(\.id.library)) {
            do {
                states[library] = .success(try await host.machines(inLibrary: library))
            } catch {
                states[library] = .failure(error)
            }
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
            state = await settle(id, observed: state)
            let previous = machine(id)?.spec
            let spec = state == .missing || state == .libraryUnavailable ? previous : (try? await host.spec(of: id)) ?? previous
            result.append(ManualMachine(id: id, ownership: reference.ownership, state: state, spec: spec, isInSelectedLibrary: id.library == selected))
        }
        machines = result.sorted { $0.id < $1.id }
    }

    /// Keeps a requested transition visible until Tart reports its end, and hands a started guest's count to the inventory.
    func settle(_ id: ManualMachineID, observed: ManualMachineState) async -> ManualMachineState {
        if observed == .running || observed == .missing || observed == .libraryUnavailable, let claim = claims.removeValue(forKey: id) {
            await admission.release(claim)
            if transitions[id] == .starting {
                transitions[id] = nil
            }
        }
        if let transition = transitions[id] {
            let ended = transition == .starting ? observed != .stopped : observed == .stopped
            if ended {
                transitions[id] = nil
            } else {
                return transition
            }
        }
        return observed
    }

    func requireAvailable(_ action: ManualMachineAction, _ id: ManualMachineID) throws {
        guard let machine = machine(id) else {
            throw ManualMachineError.unavailable("This machine is not in the list")
        }
        if let reason = machine.unavailableReason(action) {
            throw ManualMachineError.unavailable(reason)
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

    func isRunnerName(_ name: String) -> Bool {
        ManualMachineName.problem(name, existing: [], reserved: reservedNames()) != nil && ManualMachineName.problem(name, existing: [], reserved: []) == nil
    }

    func persist() {
        try? store.save(list)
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
