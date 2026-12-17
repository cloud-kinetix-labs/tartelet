import LoggingDomain
import VirtualMachineDomain

/// The example host behind a real `HostCapacityAdmission`, so a missing or unreadable template reads as it does in the app.
struct ExampleHostSnapshots: HostSnapshotProvider {
    func snapshot(template: String) async throws -> StartSnapshot {
        StartSnapshot(host: try await hostSnapshot(), template: try await guestSpec(template: template))
    }

    func hostSnapshot() async throws -> HostSnapshot {
        CapacityEstimate.example.reading.snapshot
    }

    func guestSpec(template: String) async throws -> GuestSpec {
        let pools = ["example-mac": RunnerPool.macOS, "example-linux": .linux]
        guard let pool = pools[template], let spec = CapacityEstimate.example.reading.templates[pool] else {
            throw ManualMachineError.unavailable(template)
        }
        return spec
    }
}

struct SilentLogger: Logger {
    func info(_ message: String) {}
    func error(_ message: String) {}
}
