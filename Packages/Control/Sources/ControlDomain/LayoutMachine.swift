import ControlProtocol
import VirtualMachineDomain

extension VMLayout.Machine {
    /// A machine `images list` reports, as the layout check reads it.
    init(_ image: LocalImage) {
        let guest: VMLayout.Guest = switch image.spec.os {
        case .macOS:
            .darwin
        case .linux:
            .linux
        case .other:
            .other
        }
        self.init(name: image.name, guest: guest, use: VMLayout.Use(rawValue: image.use.rawValue) ?? .unused)
    }
}
