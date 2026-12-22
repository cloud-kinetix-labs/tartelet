import ControlProtocol
import VirtualMachineDomain

extension VMLayout.Machine {
    /// A machine `images list` reports, as the layout check reads it. A guest in a Tart library other than the selected one is
    /// not managed by Tartelet; a launcher VM has no library and is.
    init(
        _ image: LocalImage, selectedLibrary: String, isProtected: Bool, pool: VMLayout.Pool?, guestName: String?
    ) {
        let guest: VMLayout.Guest = switch image.spec?.os {
        case .macOS:
            .darwin
        case .linux:
            .linux
        case .other, nil:
            .other
        }
        let isLauncher = image.library == nil
        var isRunning = false
        if case .running = image.state {
            isRunning = true
        }
        self.init(
            name: image.name, guest: guest, use: VMLayout.Use(rawValue: image.use.rawValue) ?? .unused,
            isProtected: isProtected, isRunning: isRunning,
            isManaged: isLauncher || image.library.map { ManualMachineID(library: $0, name: "").library } == selectedLibrary,
            isLauncher: isLauncher, pool: pool, guestName: guestName
        )
    }
}
