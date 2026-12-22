import ControlProtocol
import Foundation
import VirtualMachineDomain

// The JSON shapes agents read. Domain types are not Codable, so each read is projected here; reasons and
// refusals are the domain's own descriptions, the same strings the Settings window shows.

enum Secret: String, Encodable {
    case set
    case unset

    init(isSet: Bool) {
        self = isSet ? .set : .unset
    }
}

struct StatusProjection: Encodable {
    struct Pool: Encodable {
        var template: String?
        var count: Int
        var maximum: Int
        var started: Bool
        var stopping: Bool
        var heldStarts: [String: [String]]
        var startRefusal: String?
        var configuration: String
        var instruction: String?
        var sshLogin: Secret
        var runner: Runner
    }

    struct Runner: Encodable {
        var name: String
        var labels: String
        var group: String
        var disableDefaultLabels: Bool
        var disableUpdates: Bool
    }

    struct GitHub: Encodable {
        var scope: String
        var organization: String?
        var owner: String?
        var repository: String?
        var appID: Secret
        var privateKey: Secret
    }

    /// Nil when no Tart Home is chosen; `selectedLibrary` is then Tart's default.
    var tartHome: String?
    var selectedLibrary: String
    var startPoolsAtLaunch: Bool
    /// True when the headless daemon is set to start at login.
    var launchAtLogin: Bool
    var highestStartPressure: String
    var cpuOvercommit: Int
    /// True while Tartelet holds the Mac awake because `keepAwake` is on and a pool or role VM is running.
    var keepAwakeHold: Bool
    /// `daemon` or `menuBar`: the process that owns the control socket.
    var answeringProcess: String
    /// True when this run restored runner pools after a login-time start.
    var restoredPools: Bool
    /// True when this run kept the saved slots plan in force after a login-time start.
    var restoredPlan: Bool
    /// Starts a login restore could not carry out, with the reasons a normal start would name.
    var restoreBlocked: [RestoreBlockProjection]
    var pools: [String: Pool]
    /// Where work runs: the host first, then each pool's template as a VM.
    var places: [VMLayout.Listed]
    var gitHub: GitHub
}

struct RestoreBlockProjection: Encodable {
    var target: String
    var reasons: [String]
}

struct SpecProjection: Encodable {
    var os: String
    var cpus: Int
    var memoryBytes: UInt64

    init(_ spec: GuestSpec) {
        os = spec.os.rawValue
        cpus = spec.cpuCount
        memoryBytes = spec.memoryBytes
    }
}

struct CapacityProjection: Encodable {
    struct Template: Encodable {
        var name: String?
        var readable: Bool
        var spec: SpecProjection?
    }

    struct Decision: Encodable {
        /// `admit`, `hold`, or `templateMissing` while a pool with a count has no readable template.
        var state: String
        var reasons: [String]
    }

    struct LinuxFit: Encodable {
        /// `fits`, `macOSDoesNotFit`, `templateMissing` or `unknown`.
        var state: String
        var count: Int?
        var limit: String?
        var reasons: [String]?
    }

    struct Usage: Encodable {
        var resource: String
        var device: String?
        var roles: [String]?
        var reserved: UInt64
        var external: UInt64
        var committed: UInt64
        var proposed: UInt64
        var available: UInt64
        var remaining: Int64
        var blocksStart: Bool
    }

    struct Guest: Encodable {
        var directory: String
        var name: String?
        var spec: SpecProjection
        var writtenBytes: UInt64?
    }

    struct Storage: Encodable {
        var role: String
        var volume: String
        var container: String
        var containerFreeBytes: UInt64
        var volumeAvailableBytes: UInt64
    }

    struct Host: Encodable {
        var cpus: Int
        var memoryBytes: UInt64
        var memoryPressure: String
        /// The highest pressure at which a start is still admitted; critical always holds one.
        var highestStartPressure: String
        /// Virtual CPUs a start may promise per physical core.
        var cpuOvercommit: Int
        var swapUsedBytes: UInt64?
        var managedDirectory: String
        var guestsKnown: Bool
        var guestsUnknownReason: String?
        var runningGuests: [Guest]
        var storage: [Storage]
    }

    struct Managed: Encodable {
        var name: String
        var spec: SpecProjection
    }

    var counts: [String: Int]
    /// True when the counts came from flags rather than the saved settings.
    var whatIf: Bool
    var maximum: [String: Int]
    var templates: [String: Template]
    var decision: Decision
    var firstExhausted: String?
    var linuxFit: LinuxFit
    var conditions: [String]
    var externalGuestCount: Int?
    var usage: [Usage]
    var host: Host
    /// Where work runs: the host first, then each guest running now.
    var places: [VMLayout.Listed]
    var reservations: [Managed]

    init(_ estimate: CapacityEstimate, templates names: [RunnerPool: String], isWhatIf: Bool, host place: VMLayout.HostPlace) {
        let reading = estimate.reading
        let snapshot = reading.snapshot
        counts = Self.keyed(estimate.counts)
        whatIf = isWhatIf
        maximum = Self.keyed(estimate.maximumCounts)
        templates = Dictionary(uniqueKeysWithValues: RunnerPool.allCases.map { pool in
            (pool.rawValue, Template(name: names[pool], readable: reading.templates[pool] != nil, spec: reading.templates[pool].map(SpecProjection.init)))
        })
        switch estimate.decision {
        case .admit:
            decision = Decision(state: "admit", reasons: [])
        case let .hold(reasons):
            decision = Decision(state: "hold", reasons: reasons.map(\.description))
        case nil:
            let missing = RunnerPool.allCases.filter { (estimate.counts[$0] ?? 0) > 0 && reading.templates[$0] == nil }
            decision = Decision(state: "templateMissing", reasons: missing.map { "\($0.title) has a count but no readable template" })
        }
        firstExhausted = estimate.firstExhausted?.description
        linuxFit = Self.linuxFit(estimate.linuxFit(macOSCount: estimate.counts[.macOS] ?? 0))
        conditions = estimate.conditions.map(\.description)
        externalGuestCount = estimate.externalGuestCount
        usage = estimate.usage.map(Self.usage)
        var guestsUnknownReason: String?
        var runningGuests: [Guest] = []
        switch snapshot.guests {
        case let .known(guests):
            runningGuests = guests.map { Guest(directory: $0.vmDirectory, name: $0.displayName, spec: SpecProjection($0.spec), writtenBytes: $0.writtenBytes) }
        case let .unknown(reason):
            guestsUnknownReason = reason
        }
        host = Host(
            cpus: snapshot.physicalCPUCount,
            memoryBytes: snapshot.physicalMemoryBytes,
            memoryPressure: snapshot.memoryPressure.rawValue,
            highestStartPressure: reading.policy.highestStartPressure.rawValue,
            cpuOvercommit: reading.policy.cpuOvercommit,
            swapUsedBytes: snapshot.swapUsedBytes,
            managedDirectory: snapshot.managedVirtualMachinesDirectory,
            guestsKnown: guestsUnknownReason == nil,
            guestsUnknownReason: guestsUnknownReason,
            runningGuests: runningGuests,
            storage: StorageRole.allCases.compactMap { role in
                snapshot.storage[role].map { location in
                    Storage(
                        role: role.rawValue, volume: location.volume, container: location.container,
                        containerFreeBytes: location.containerFreeBytes, volumeAvailableBytes: location.volumeAvailableBytes
                    )
                }
            }
        )
        places = [VMLayout.Listed.host(place)] + runningGuests.map { guest in
            VMLayout.Listed(
                where: "vm", name: guest.name ?? (guest.directory as NSString).lastPathComponent, system: guest.spec.os, state: "running",
                cpus: guest.spec.cpus, memoryBytes: guest.spec.memoryBytes
            )
        }
        reservations = reading.committed.map { Managed(name: $0.name, spec: SpecProjection($0.spec)) }
    }

    private static func keyed(_ counts: [RunnerPool: Int]) -> [String: Int] {
        Dictionary(uniqueKeysWithValues: counts.map { ($0.key.rawValue, $0.value) })
    }

    private static func linuxFit(_ fit: CapacityEstimate.LinuxFit) -> LinuxFit {
        switch fit {
        case let .fits(count, .shortfall(shortfall)):
            LinuxFit(state: "fits", count: count, limit: shortfall.description)
        case let .fits(count, .poolMaximum(maximum)):
            LinuxFit(state: "fits", count: count, limit: "Linux allows at most \(maximum) virtual machines")
        case let .macOSDoesNotFit(shortfalls):
            LinuxFit(state: "macOSDoesNotFit", reasons: shortfalls.map(\.description))
        case let .templateMissing(pool):
            LinuxFit(state: "templateMissing", reasons: ["\(pool.title) has no readable template"])
        case let .unknown(reason):
            LinuxFit(state: "unknown", reasons: [reason.description])
        }
    }

    private static func usage(_ row: ResourceUsage) -> Usage {
        var usage = Usage(
            resource: "", reserved: row.reserved, external: row.external, committed: row.committed,
            proposed: row.proposed, available: row.available, remaining: row.remaining, blocksStart: row.blocksStart
        )
        switch row.resource {
        case .cpu:
            usage.resource = "cpu"
        case .memory:
            usage.resource = "memory"
        case .macOSGuests:
            usage.resource = "macOSGuests"
        case let .storage(device, roles):
            usage.resource = "storage"
            usage.device = device
            usage.roles = roles.map(\.rawValue)
        }
        return usage
    }
}

struct MachineChangeProjection: Encodable {
    var name: String
    var action: String
    var state: String
}

/// A command that ran in a guest. The envelope exit is 0; the guest's own exit code is `exitCode`.
struct GuestCommandProjection: Encodable {
    var vm: String
    var exitCode: Int32
    var stdout: String
    var stderr: String
    var stdoutTruncated: Bool
    var stderrTruncated: Bool

    init(vm: String, _ result: GuestCommandResult) {
        self.vm = vm
        exitCode = result.exitCode
        stdout = result.stdout
        stderr = result.stderr
        stdoutTruncated = result.stdoutTruncated
        stderrTruncated = result.stderrTruncated
    }
}

/// A file or folder copied into or out of a guest.
struct GuestCopyProjection: Encodable {
    var vm: String
    var destination: String
    var bytesCopied: Int64

    init(vm: String, _ result: GuestCopyResult) {
        self.vm = vm
        destination = result.destination
        bytesCopied = result.bytesCopied
    }
}

struct ImagesProjection: Encodable {
    struct Machine: Encodable {
        /// `host` for the Mac itself, `vm` for a Tart machine or a launcher VM.
        var `where`: String
        var name: String
        var library: String?
        var system: String
        var cpus: Int?
        var memoryBytes: UInt64?
        var state: String
        var protected: Bool
        var use: String
    }

    var selectedLibrary: String
    /// The local machines only, as before.
    var machines: [Machine]
    var staleReferences: [VMLayout.StaleReference]
    /// Where work runs: the host first, then each machine, each saying `where`.
    var places: [Machine]

    init(
        selectedLibrary: String, images: [LocalImage], staleReferences: [VMLayout.StaleReference],
        host: VMLayout.HostPlace, isProtected: (String) -> Bool
    ) {
        self.selectedLibrary = selectedLibrary
        self.staleReferences = staleReferences
        let hostRow = Machine(
            where: "host", name: host.name, library: nil, system: "darwin", cpus: host.cpus, memoryBytes: host.memoryBytes,
            state: "running", protected: false, use: "host"
        )
        machines = images.map { image in
            Machine(
                where: "vm",
                name: image.name,
                library: image.library,
                system: image.spec?.os.rawValue ?? "unreadable",
                cpus: image.spec?.cpuCount,
                memoryBytes: image.spec?.memoryBytes,
                state: ManualMachinesProjection.state(image.state).0,
                protected: isProtected(image.name),
                use: image.use.rawValue
            )
        }
        places = [hostRow] + machines
    }
}

struct ManualMachinesProjection: Encodable {
    struct Machine: Encodable {
        var name: String
        /// Nil for a VM another tool runs through its launcher, which has no Tart library.
        var library: String?
        var ownership: String
        var state: String
        var stateDetail: String?
        /// False for a VM another tool runs, which has no Tart library.
        var inSelectedLibrary: Bool
        var protected: Bool
        var spec: SpecProjection?
        /// Actions the Settings window would offer now.
        var available: [String]
        /// Why each other action is not offered, in the Settings window's words.
        var unavailable: [String: String]
    }

    struct Guest: Encodable {
        var name: String?
        var directory: String
        var spec: SpecProjection
    }

    /// A Tart machine left off `machines` because a launcher VM claims its name, when that claim is in doubt. A launcher
    /// running its own guest is not listed.
    struct Hidden: Encodable {
        var name: String
        var library: String
        var launcher: String
        var note: String
    }

    var selectedLibrary: String
    var machines: [Machine]
    var otherGuests: [Guest]
    var hiddenByLauncher: [Hidden]
    var storeProblem: String?

    @MainActor
    init(_ manualMachines: ManualMachines) {
        selectedLibrary = ManualMachineID(library: manualMachines.selectedLibrary(), name: "").library
        machines = manualMachines.machines.map(Self.machine)

        otherGuests = manualMachines.otherGuests.map { Guest(name: $0.displayName, directory: $0.vmDirectory, spec: SpecProjection($0.spec)) }
        hiddenByLauncher = manualMachines.hiddenByLauncher.compactMap { hidden in
            hidden.note.map { Hidden(name: hidden.id.name, library: hidden.id.library, launcher: hidden.launcher, note: $0) }
        }
        storeProblem = manualMachines.storeProblem
    }

    static func machine(_ machine: ManualMachine) -> Machine {
        let actions: [(String, ManualMachineAction)] = [("open", .open), ("start", .start), ("shutDown", .shutDown)]
        let (state, detail) = Self.state(machine.state)
        return Machine(
            name: machine.id.name,
            library: machine.id.isLauncher ? nil : machine.id.library,
            ownership: machine.ownership.rawValue,
            state: state,
            stateDetail: detail,
            inSelectedLibrary: !machine.id.isLauncher && machine.isInSelectedLibrary,
            protected: machine.isProtected,
            spec: machine.spec.map(SpecProjection.init),
            available: actions.filter { machine.unavailableReason($0.1) == nil }.map(\.0),
            unavailable: Dictionary(uniqueKeysWithValues: actions.compactMap { name, action in machine.unavailableReason(action).map { (name, $0) } })
        )
    }

    static func state(_ state: ManualMachineState) -> (String, String?) {
        switch state {
        case .running:
            ("running", nil)
        case .stopped:
            ("stopped", nil)
        case .suspended:
            ("suspended", nil)
        case .starting:
            ("starting", nil)
        case .stopping:
            ("stopping", nil)
        case .missing:
            ("missing", nil)
        case .libraryUnavailable:
            ("libraryUnavailable", nil)
        case let .unknown(reason):
            ("unknown", reason)
        }
    }
}
