import Foundation

public extension VMSizing {
    struct HostReading: Encodable, Equatable, Sendable {
        /// This is the host, bare metal: the one row of the proposal that is not a VM.
        public var `where` = "host"
        public var cpus: Int
        public var memoryGiB: Int
        public var macOSSeatLimit: Int
        public var cpuOvercommit: Int
        public var memoryPressure: String
        public var swapUsedGiB: Int?
        public var guestVCPUs: Int
        public var guestMemoryGiB: Int
        public var macOSGuests: Int
        public var overCommitted: Bool
        public var reasons: [String]
    }

    /// What the guests may use: CPU and memory after the host's reserve, the memory ceiling and the other tools' guests.
    struct Budget: Encodable, Equatable, Sendable {
        public var vcpus: Int
        public var memoryGiB: Int
        public var memoryCeilingGiB: Int
        public var fixedVCPUs: Int
        public var fixedMemoryGiB: Int
        /// What the host keeps free for the stages of the project that run on it, taken off CPU and memory before any guest.
        public var hostVCPUs = 0
        public var hostMemoryGiB = 0
    }

    struct Candidate: Encodable, Equatable, Sendable {
        public var name: String
        public var amount: Int
    }

    /// Set when there is too little of one resource for a dev VM at its floor beside one CI guest: nothing is proposed below a floor.
    struct Shortfall: Encodable, Equatable, Sendable {
        public var resource: String
        public var unit: String
        public var needed: Int
        public var available: Int
        public var toFree: Int
        /// Guests that would free enough, a protected VM never among them.
        public var stop: [Candidate]
        public var why: String
    }

    struct RolePlan: Encodable, Equatable, Sendable {
        public var `where` = "vm"
        public var role: String
        public var system: String
        public var count: Int
        public var vcpus: Int
        public var memoryGiB: Int
        public var existing: [String]
        public var note: String?
    }

    struct Seats: Encodable, Equatable, Sendable {
        public var limit: Int
        public var ciNight: Int
        public var ciDay: Int
        public var devSystem: String
    }

    struct PresetPlan: Encodable, Equatable, Sendable {
        public var name: String
        public var pool: Int
        public var vms: [String]
        public var when: String
    }

    struct PoolPlan: Encodable, Equatable, Sendable {
        public var `where` = "vm"
        public var pool: String
        public var count: Int
        public var currentCount: Int
        public var maximum: Int
        public var template: String?
        public var vcpus: Int
        public var memoryGiB: Int
        public var basis: String
    }

    struct Limits: Encodable, Equatable, Sendable {
        public var macOSCount: String?
        public var linuxCount: String?
        public var vcpus: String
        public var memoryGiB: String
    }

    struct Reasoned: Encodable, Equatable, Sendable {
        public var name: String
        public var value: String
        public var reason: String
    }

    struct Figure: Encodable, Equatable, Sendable {
        public var name: String
        public var value: String
    }

    struct Step: Encodable, Equatable, Sendable {
        public var command: String
        public var why: String
    }

    struct Proposal: Encodable, Equatable, Sendable {
        public var dryRun: Bool
        public var basis: String
        public var targetQueueP90Seconds: Int
        public var host: HostReading
        public var budget: Budget
        public var shortfall: Shortfall?
        public var hostStages: VMLayout.HostNeeds?
        public var roles: [RolePlan]
        public var seats: Seats
        public var presets: [PresetPlan]
        public var pools: [PoolPlan]
        public var autotune: Limits
        public var defaults: [Reasoned]
        public var figures: [Figure]
        public var commands: [Step]
        public var next: [Step]
        public var notes: [String]
        public var staleReferences: [VMLayout.StaleReference]
    }
}
