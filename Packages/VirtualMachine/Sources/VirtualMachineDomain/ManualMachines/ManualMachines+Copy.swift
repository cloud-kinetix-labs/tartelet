import Foundation

/// Copying a file or folder into or out of a manual VM. The VM is found the same way `vm exec` finds it.
extension ManualMachines {
    /// Copies between the host and the manual VM named `name`. A VM that is not running is refused and never started.
    public func copyFile(_ name: String, _ request: GuestCopyRequest) async throws -> GuestCopyResult {
        do {
            return try await host.copy(try await commandRoute(to: name, words: .copy), request)
        } catch let error as GuestCommandError {
            throw GuestCopyError.from(error)
        }
    }
}
