import Foundation

public extension VMLayout {
    struct StaleReference: Encodable, Equatable, Sendable {
        public let name: String
        public let library: String
        public let fix: String

        public init(name: String, library: String) {
            self.name = name
            self.library = library
            let plain = name.allSatisfy { $0.isLetter || $0.isNumber || "-_.".contains($0) }
            let argument = plain ? name : "'" + name.replacingOccurrences(of: "'", with: "'\\''") + "'"
            fix = "tartelet vm remove \(argument)"
        }
    }

    /// One row of `status`, `capacity` and `slots`: the host first, then each VM, each saying where it runs.
    struct Listed: Encodable, Equatable, Sendable {
        public var `where`: String
        public var name: String
        public var system: String
        public var state: String
        public var detail: String?
        public var cpus: Int?
        public var memoryBytes: UInt64?

        public init(
            where place: String, name: String, system: String, state: String, detail: String? = nil, cpus: Int? = nil,
            memoryBytes: UInt64? = nil
        ) {
            self.where = place
            self.name = name
            self.system = system
            self.state = state
            self.detail = detail
            self.cpus = cpus
            self.memoryBytes = memoryBytes
        }

        /// The Mac itself, which every listing shows as its own row.
        public static func host(_ host: HostPlace) -> Listed {
            Listed(
                where: "host", name: host.name, system: Guest.darwin.rawValue, state: "running",
                detail: "bare metal, no VM", cpus: host.cpus, memoryBytes: host.memoryBytes
            )
        }
    }
}
