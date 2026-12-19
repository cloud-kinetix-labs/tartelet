import Foundation

/// How a Mac's macOS seats are split: `pool` seats for the external runner pool and one seat for each role VM named.
public struct SlotSplit: Codable, Equatable, Sendable {
    public var pool: Int
    public var vms: [String]

    public init(pool: Int, vms: [String]) {
        self.pool = pool
        self.vms = vms
    }

    public var seats: Int {
        pool + vms.count
    }

    /// The same split, whatever order its VMs were named in.
    public func isSame(as other: Self) -> Bool {
        pool == other.pool && vms.sorted() == other.vms.sorted()
    }
}

/// `Slots/plan.json`: written only by the app, read by the external pool. Each write is a new generation.
public struct SlotPlan: Codable, Equatable, Sendable {
    public struct Seats: Codable, Equatable, Sendable {
        public var macOS: Int
    }

    public static let currentSchema = 1

    public var schema: Int
    public var generation: Int
    public var externalPool: Seats
    public var vms: [String]
    public var updatedAt: Date

    public init(generation: Int, split: SlotSplit, updatedAt: Date) {
        schema = Self.currentSchema
        self.generation = generation
        externalPool = Seats(macOS: split.pool)
        vms = split.vms
        self.updatedAt = updatedAt
    }

    public var split: SlotSplit {
        SlotSplit(pool: externalPool.macOS, vms: vms)
    }
}

public struct SlotPreset: Codable, Equatable, Sendable {
    public var name: String
    public var pool: Int
    public var vms: [String]

    public init(name: String, split: SlotSplit) {
        self.name = name
        pool = split.pool
        vms = split.vms
    }

    public var split: SlotSplit {
        SlotSplit(pool: pool, vms: vms)
    }
}

/// `Slots/slots.json`: the operator's roles and presets, and the last generation the app carried out. Only the app reads it.
public struct SlotsConfig: Codable, Equatable, Sendable {
    public var schema = 1
    /// VMs tagged as roles. A role's name is its VM's name.
    public var roles: [ManualMachineID] = []
    public var presets: [SlotPreset] = []
    /// The newest generation that reached its plan. The app acts on a generation only until it settles, so a VM the
    /// operator stops or starts by hand afterwards is left as it is until the next write, unless that role's restart
    /// setting is on and the role stopped unexpectedly while the plan still gave it a seat.
    public var settledGeneration = 0
    /// Role names whose unexpected stop is restarted while the plan still gives them a seat. Off unless named here.
    public var restart: [String] = []

    public init() {}

    enum CodingKeys: String, CodingKey {
        case schema, roles, presets, settledGeneration, restart
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        schema = try container.decodeIfPresent(Int.self, forKey: .schema) ?? 1
        roles = try container.decodeIfPresent([ManualMachineID].self, forKey: .roles) ?? []
        presets = try container.decodeIfPresent([SlotPreset].self, forKey: .presets) ?? []
        settledGeneration = try container.decodeIfPresent(Int.self, forKey: .settledGeneration) ?? 0
        restart = try container.decodeIfPresent([String].self, forKey: .restart) ?? []
    }
}

/// `Slots/external-pool.json`: written only by the external pool.
public struct ExternalPoolReport: Codable, Equatable, Sendable {
    public struct Guests: Codable, Equatable, Sendable {
        public var running: Int
        public var starting: Int
        public var busy: Int

        public init(running: Int, starting: Int, busy: Int) {
            self.running = running
            self.starting = starting
            self.busy = busy
        }
    }

    public static let currentSchema = 1

    public var schema: Int
    /// The newest plan generation whose cap every macOS start the pool begins from now on obeys. `starting` counts any
    /// start already under way when it applied it.
    public var appliedGeneration: Int
    public var macOS: Guests
    public var notes: [String]?
    public var updatedAt: Date

    public init(appliedGeneration: Int, macOS: Guests, notes: [String]? = nil, updatedAt: Date) {
        schema = Self.currentSchema
        self.appliedGeneration = appliedGeneration
        self.macOS = macOS
        self.notes = notes
        self.updatedAt = updatedAt
    }

    public var holding: Int {
        macOS.running + macOS.starting
    }
}

/// What reading `external-pool.json` found. A missing report and an unreadable one are kept apart: neither means
/// the pool has applied a plan, and neither is a stale report.
public enum ExternalPoolReading: Equatable, Sendable {
    case missing
    case unreadable(String)
    case report(ExternalPoolReport)
}

/// The `Slots/` folder. The app's lives in its Application Support folder; a test points one at a temporary folder.
public protocol SlotStore: Sendable {
    var directory: String { get }
    func loadConfig() throws -> SlotsConfig
    func saveConfig(_ config: SlotsConfig) throws
    func loadPlan() throws -> SlotPlan?
    func savePlan(_ plan: SlotPlan) throws
    func readReport() -> ExternalPoolReading
}
