import Foundation

/// How Tartelet already uses a local Tart machine, or a launcher VM that stands for one.
public enum ImageUse: String, Sendable {
    case poolTemplate
    case slotsRole
    case manualVM
    case runnerClone
    case unused
}

/// One local machine `images list` reports. A launcher VM has no Tart library.
public struct LocalImage: Equatable, Sendable {
    public var name: String
    public var library: String?
    public var spec: GuestSpec?
    public var state: ManualMachineState
    public var use: ImageUse

    public init(name: String, library: String?, spec: GuestSpec?, state: ManualMachineState, use: ImageUse) {
        self.name = name
        self.library = library
        self.spec = spec
        self.state = state
        self.use = use
    }
}
