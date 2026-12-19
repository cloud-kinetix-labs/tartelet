import Foundation
import VirtualMachineDomain

/// In-memory Tart libraries for tests of `ManualMachines` and of everything that reads it.
@MainActor
public final class FakeManualHost: ManualMachineHost {
    public enum LaunchBehavior {
        case runs
        case exits(Int32)
        case hangs
    }

    public var libraries: [String: [String: TartMachineState]] = [:]
    public var running: [ManualMachineID] = []
    public var otherGuests: [RunningGuest] = []
    public var spec = GuestSpec(os: .macOS, cpuCount: 4, memoryBytes: 8 << 30)
    /// Specs by machine name; any other machine has `spec`.
    public var specs: [String: GuestSpec] = [:]
    public var launched: [ManualMachineID] = []
    public var broughtForward: [ManualMachineID] = []
    public var shutdownRequests: [ManualMachineID] = []
    public var clones: [ManualMachineID] = []
    public private(set) var deleted: [ManualMachineID] = []
    /// Names whose delete throws, as a Tart delete that refuses would.
    public var deleteFailures: [String: String] = [:]
    public var launchFailure: String?
    public var shutdownFailure: String?
    public var stopOnShutdown = false
    /// What the launched `tart run` does: reach running, exit at once with a status, or stay alive without running.
    public var launchBehavior = LaunchBehavior.runs
    public private(set) var lastLaunch: FakeLaunch?
    public private(set) var libraryReads = 0
    /// Awaited by every spec read, so a test can hold a refresh half way through.
    public var beforeSpec: (@MainActor () async -> Void)?
    /// What the host says each library really is, as the file system would: two spellings of one folder share a value.
    /// A library not listed is its own folder, named by its path.
    public var libraryIdentities: [String: String] = [:]
    /// Libraries whose folder cannot be read in time, such as one on a stuck volume.
    public var unreadableLibraries: Set<String> = []
    public private(set) var identityReads = 0
    /// Libraries whose folder no longer exists, as opposed to one that is merely offline or unreadable.
    public var deletedLibraries: Set<String> = []
    /// Machines that are on disk but that a flaky `tart list` leaves out.
    public var omittedFromList: Set<ManualMachineID> = []
    /// When true, every library read fails as a missing Tart binary would.
    public var tartMissing = false

    public init() {}

    public func libraryWasDeleted(_ library: String) async -> Bool {
        deletedLibraries.contains(library)
    }

    /// The disk is `libraries`: a machine is deleted when its readable library no longer holds it.
    public func machineWasDeleted(_ id: ManualMachineID) async -> Bool {
        libraries[id.library].map { $0[id.name] == nil } ?? false
    }

    public func machines(inLibrary library: String) async throws -> [String: TartMachineState] {
        libraryReads += 1
        if tartMissing {
            throw ManualMachineError.tartMissing
        }
        guard let machines = libraries[library] else {
            throw ManualMachineError.libraryUnavailable(library)
        }
        return machines.filter { !omittedFromList.contains(ManualMachineID(library: library, name: $0.key)) }
    }

    public func spec(of id: ManualMachineID) async throws -> GuestSpec {
        await beforeSpec?()
        return specs[id.name] ?? spec
    }

    public func libraryIdentity(of library: String) async -> String? {
        identityReads += 1
        return unreadableLibraries.contains(library) ? nil : libraryIdentities[library] ?? library
    }

    public func runningGuests() async -> (tart: [ManualMachineID], other: [RunningGuest]) {
        (running, otherGuests)
    }

    public func clone(_ source: String, as id: ManualMachineID) async throws {
        clones.append(id)
        libraries[id.library]?[id.name] = .stopped
    }

    public func delete(_ id: ManualMachineID) async throws {
        if let message = deleteFailures[id.name] {
            throw FakeHostError(message: message)
        }
        deleted.append(id)
        libraries[id.library]?[id.name] = nil
        running.removeAll { $0 == id }
    }

    public func launch(_ id: ManualMachineID) async throws -> ManualLaunch {
        if let launchFailure {
            throw FakeHostError(message: launchFailure)
        }
        launched.append(id)
        let launch = FakeLaunch()
        lastLaunch = launch
        switch launchBehavior {
        case .runs:
            libraries[id.library]?[id.name] = .running
        case let .exits(status):
            launch.exitStatus = status
        case .hangs:
            break
        }
        return launch
    }

    public func requestShutdown(_ id: ManualMachineID, os: GuestOS?) async throws {
        if let shutdownFailure {
            throw FakeHostError(message: shutdownFailure)
        }
        shutdownRequests.append(id)
        if stopOnShutdown {
            libraries[id.library]?[id.name] = .stopped
        }
    }

    public func bringForward(_ id: ManualMachineID) async throws {
        broughtForward.append(id)
    }

    public private(set) var execCommands: [GuestExec] = []
    /// What an exec answers once it ran, when `execFailure` stays nil.
    public var execResult = GuestCommandResult(exitCode: 0)
    /// The defect a test injects: every exec throws it, after `execDelay`.
    public var execFailure: GuestCommandError?
    public var execDelay: Duration?
    /// The command answers with what it read on its standard input, as a guest round trip would.
    public var execEchoesInput = false

    public func exec(_ id: ManualMachineID, _ command: GuestCommand) async throws -> GuestCommandResult {
        execCommands.append(GuestExec(id: id, command: command))
        try Task.checkCancellation()
        if let execDelay {
            if execDelay > command.timeout {
                try await Task.sleep(for: command.timeout)
                throw GuestCommandError(
                    .timedOut,
                    "The command outlasted --timeout. Tartelet stopped waiting; the command may still be running in the VM."
                )
            }
            try await Task.sleep(for: execDelay)
        }
        if let execFailure {
            throw execFailure
        }
        return execEchoesInput
            ? GuestCommandResult(exitCode: execResult.exitCode, stdout: String(decoding: command.standardInput, as: UTF8.self))
            : execResult
    }

    /// Addresses by machine name. A running machine with no entry has no address yet.
    public var ipAddresses: [String: String] = [:]

    public func ipAddress(of id: ManualMachineID) async throws -> String {
        guard let address = ipAddresses[id.name], !address.isEmpty else {
            throw ManualMachineError.unavailable("Tart has no IP address for \(id.name)")
        }
        return address
    }
}

/// Records the last SSH probe. The password is kept only so a test can see the login was used; replies never include it.
public final class FakeGuestSSHProbe: GuestSSHProbe, @unchecked Sendable {
    public var answers = true
    public private(set) var lastHost: String?
    public private(set) var lastUsername: String?
    public private(set) var probes = 0

    public init() {}

    public func answers(host: String, username: String, password: String) async -> Bool {
        probes += 1
        lastHost = host
        lastUsername = username
        _ = password
        return answers
    }
}

/// One command a test's Tart ran in a guest.
public struct GuestExec: Equatable, Sendable {
    public var id: ManualMachineID
    public var command: GuestCommand

    public init(id: ManualMachineID, command: GuestCommand) {
        self.id = id
        self.command = command
    }
}

public final class FakeLaunch: ManualLaunch, @unchecked Sendable {
    public var exitStatus: Int32?

    public init() {}
}

public final class FakeManualStore: ManualMachineStore, @unchecked Sendable {
    public var saved: ManualMachineList
    public var loadFailure: String?
    public private(set) var saves = 0

    public init(saved: ManualMachineList = ManualMachineList()) {
        self.saved = saved
    }

    public func load() throws -> ManualMachineList {
        if let loadFailure {
            throw FakeHostError(message: loadFailure)
        }
        return saved
    }

    public func save(_ list: ManualMachineList) throws {
        saves += 1
        saved = list
    }
}

/// Simulated launcher VMs: each one answers its three configured commands from a few settings a test changes.
@MainActor
public final class FakeLauncherHost: LauncherHost {
    public final class Machine {
        /// The first line the status command prints; `running` and `stopped` are the ones the app understands.
        public var status = "stopped"
        public var statusExit: Int32 = 0
        public var startExit: Int32 = 0
        public var stopExit: Int32 = 0
        public var startOutput = ""
        public var stopOutput = ""
        /// What a successful command leaves behind; false models a launcher that exits 0 and changes nothing.
        public var startRuns = true
        public var stopStops = true
        public var startTimesOut = false
        public var stopTimesOut = false
        public var statusTimesOut = false
        public var statusReads = 0
    }

    private var vms: [String: (vm: Machine, role: String)] = [:]
    public private(set) var ran: [String] = []
    /// How long every command takes before it runs, as on a Mac too busy to answer promptly.
    public var latency: Duration = .zero

    public init() {}

    @discardableResult
    public func add(_ machine: LauncherMachine, status: String = "stopped") -> Machine {
        let vm = Machine()
        vm.status = status
        vms[machine.startCommand] = (vm, "start")
        vms[machine.stopCommand] = (vm, "stop")
        vms[machine.statusCommand] = (vm, "status")
        return vm
    }

    public func run(_ command: String, timeout: Duration) async throws -> LauncherResult {
        if latency > .zero {
            try? await Task.sleep(for: latency)
        }
        ran.append(command)
        guard let (vm, role) = vms[command] else {
            return LauncherResult(exitStatus: 127, output: "command not found")
        }
        switch role {
        case "start":
            if vm.startTimesOut {
                throw LauncherCommandError.timedOut
            }
            if vm.startExit == 0, vm.startRuns {
                vm.status = "running (pid 1)"
            }
            return LauncherResult(exitStatus: vm.startExit, output: vm.startOutput)
        case "stop":
            if vm.stopTimesOut {
                throw LauncherCommandError.timedOut
            }
            if vm.stopExit == 0, vm.stopStops {
                vm.status = "stopped"
            }
            return LauncherResult(exitStatus: vm.stopExit, output: vm.stopOutput)
        default:
            vm.statusReads += 1
            if vm.statusTimesOut {
                throw LauncherCommandError.timedOut
            }
            return LauncherResult(exitStatus: vm.statusExit, output: vm.status + "\n{\"event\":\"ready\"}\n")
        }
    }
}

public final class FakeProtectionStore: ManualMachineProtectionStore, @unchecked Sendable {
    public var saved: Set<String>
    public var loadFailure: String?
    public private(set) var saves = 0

    public init(saved: Set<String> = []) {
        self.saved = saved
    }

    public func load() throws -> Set<String> {
        if let loadFailure {
            throw FakeHostError(message: loadFailure)
        }
        return saved
    }

    public func save(_ names: Set<String>) throws {
        saves += 1
        saved = names
    }
}

public final class FakeLauncherStore: LauncherMachineStore, @unchecked Sendable {
    public var saved: [LauncherMachine]
    public var loadFailure: String?
    public private(set) var saves = 0

    public init(saved: [LauncherMachine] = []) {
        self.saved = saved
    }

    public func load() throws -> [LauncherMachine] {
        if let loadFailure {
            throw FakeHostError(message: loadFailure)
        }
        return saved
    }

    public func save(_ machines: [LauncherMachine]) throws {
        saves += 1
        saved = machines
    }
}

public extension LauncherMachine {
    /// A launcher VM as a test writes it: three commands of an example launcher and a size of 2 CPUs and 8 GiB.
    static func example(
        _ name: String = "example-vm", cpuCount: Int = 2, memoryBytes: UInt64 = 8 << 30, guestName: String? = nil
    ) -> LauncherMachine {
        LauncherMachine(
            name: name,
            startCommand: "vm-launcher --vm \(name) up",
            stopCommand: "vm-launcher --vm \(name) down",
            statusCommand: "vm-launcher --vm \(name) status",
            cpuCount: cpuCount,
            memoryBytes: memoryBytes,
            guestName: guestName
        )
    }
}

@MainActor
public final class FakeManualAdmission: ManualMachineAdmission {
    public var refusal: [CapacityHoldReason]?
    public private(set) var checks = 0
    public private(set) var held: [String] = []
    public private(set) var admittedSpecs: [GuestSpec] = []
    public var delay: Duration?

    public init(refusal: [CapacityHoldReason]? = nil) {
        self.refusal = refusal
    }

    public func admitNow(slot: String, spec: GuestSpec) async throws -> AdmissionClaim {
        admittedSpecs.append(spec)
        return try await admitNow(slot: slot, template: slot)
    }

    public func admitNow(slot: String, template: String) async throws -> AdmissionClaim {
        checks += 1
        if let delay {
            try await Task.sleep(for: delay)
        }
        if let refusal {
            throw CapacityRefusal(reasons: refusal)
        }
        held.append(slot)
        return AdmissionClaim(slot: slot)
    }

    public func release(_ claim: AdmissionClaim) async {
        held.removeAll { $0 == claim.slot }
    }
}

public struct FakeHostError: LocalizedError {
    public let message: String

    public init(message: String) {
        self.message = message
    }

    public var errorDescription: String? {
        message
    }
}
