/// What a fleet did with one slot or with itself, for local history. Carries names and reasons only,
/// never job output or credentials. A started guest is available to GitHub until it exits; whether a
/// runner actually registered is only proved by the job GitHub assigns to it.
public struct VirtualMachineLifecycleEvent: Equatable, Sendable {
    public enum Kind: String, Codable, Sendable {
        /// `detail` is the number of slots.
        case fleetStarted
        case fleetStopped
        /// `detail` names the capacity reasons.
        case held
        case admitted
        case cloneFailed
        case started
        /// The guest acknowledged that its runner launched. Registration is still proved only by GitHub assigning it a job.
        case runnerLaunched
        case exited
        case deleted
        case deleteFailed
    }

    public let kind: Kind
    /// Nil for events about the whole fleet.
    public let slot: String?
    public let template: String
    public let detail: String?

    public init(kind: Kind, slot: String?, template: String, detail: String? = nil) {
        self.kind = kind
        self.slot = slot
        self.template = template
        self.detail = detail
    }
}
