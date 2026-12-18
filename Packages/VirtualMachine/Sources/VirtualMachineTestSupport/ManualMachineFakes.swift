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
    public var launchFailure: String?
    public var shutdownFailure: String?
    public var stopOnShutdown = false
    /// What the launched `tart run` does: reach running, exit at once with a status, or stay alive without running.
    public var launchBehavior = LaunchBehavior.runs
    public private(set) var lastLaunch: FakeLaunch?
    public private(set) var libraryReads = 0

    public init() {}

    public func machines(inLibrary library: String) async throws -> [String: TartMachineState] {
        libraryReads += 1
        guard let machines = libraries[library] else {
            throw ManualMachineError.libraryUnavailable(library)
        }
        return machines
    }

    public func spec(of id: ManualMachineID) async throws -> GuestSpec {
        specs[id.name] ?? spec
    }

    public func runningGuests() async -> (tart: [ManualMachineID], other: [RunningGuest]) {
        (running, otherGuests)
    }

    public func clone(_ source: String, as id: ManualMachineID) async throws {
        clones.append(id)
        libraries[id.library]?[id.name] = .stopped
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

@MainActor
public final class FakeManualAdmission: ManualMachineAdmission {
    public var refusal: [CapacityHoldReason]?
    public private(set) var checks = 0
    public private(set) var held: [String] = []
    public var delay: Duration?

    public init(refusal: [CapacityHoldReason]? = nil) {
        self.refusal = refusal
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
