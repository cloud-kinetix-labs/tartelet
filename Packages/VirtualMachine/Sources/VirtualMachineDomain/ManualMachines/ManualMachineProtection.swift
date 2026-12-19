import Foundation

/// Names marked so `vm remove` refuses them until the mark is cleared. A name may be a manual VM, a launcher VM,
/// or a template that is not on the manual list.
public protocol ManualMachineProtectionStore: Sendable {
    func load() throws -> Set<String>
    func save(_ names: Set<String>) throws
}
