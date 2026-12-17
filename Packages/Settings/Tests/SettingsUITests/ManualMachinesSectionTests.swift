import AppKit
import SettingsData
@testable import SettingsUI
import SwiftUI
import VirtualMachineDomain
import XCTest

/// Renders the Virtual Machines tab with synthetic manual machines and no GitHub account.
/// With `TARTELET_SETTINGS_SNAPSHOT_DIR` set, writes light and dark PNGs of the top and of the Manual VMs section.
@MainActor
final class ManualMachinesSectionTests: XCTestCase {
    private var windows: [NSWindow] = []

    override func tearDown() {
        windows.forEach { $0.close() }
        windows = []
        super.tearDown()
    }

    func testManualVMsSitBelowThePoolsWithStatusOwnershipAndReasons() async throws {
        let suite = "ManualMachinesSectionTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = AppStorageSettingsStore(userDefaults: defaults)
        store[pool: .macOS, \.virtualMachine] = .virtualMachine("example-mac")
        store[pool: .linux, \.virtualMachine] = .virtualMachine("example-linux")
        let machines = ManualMachines(
            host: SyntheticManualHost(), store: MemoryManualStore(), admission: RefusingAdmission(),
            selectedLibrary: { "/Example/runners" }, reservedNames: { ["example-mac", "example-linux"] }
        )
        await machines.refresh()
        try await machines.createCopy(of: "linux-base", named: "dev-linux")
        XCTAssertEqual(machines.machines.map(\.id.name), ["dev-linux", "qa-desk-1", "qa-desk-2"])
        XCTAssertEqual(machines.otherGuests.map(\.displayName), ["Desktop"])
        XCTAssertNil(machines.machine(ManualMachineID(library: "/Example/qa", name: "qa-desk-1"))?.unavailableReason(.open))
        XCTAssertNotNil(machines.machine(ManualMachineID(library: "/Example/qa", name: "qa-desk-1"))?.unavailableReason(.shutDown))

        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            for (height, part) in [(450, "top"), (1100, "manual")] {
                let view = VirtualMachineSettingsView(
                    settingsStore: store,
                    credentialsStores: [.macOS: MemoryLogin(""), .linux: MemoryLogin("")],
                    virtualMachinesSourceNameRepository: Names(),
                    maximumLinuxCount: 18,
                    readCapacity: { _ in CapacityEstimate.example.reading },
                    isSettingsEnabled: true,
                    isPoolSettingsEnabled: { _ in true },
                    manualMachines: machines
                )
                .environment(SyntheticHistory.make())
                let host = render(view, size: NSSize(width: 650, height: CGFloat(height)), appearance: appearance)
                try snapshot(host, named: "manual-vms-\(part)-\(appearance == .aqua ? "light" : "dark")")
            }
        }
        XCTAssertEqual(store[pool: .linux, \.numberOfVirtualMachines], 0, "showing manual VMs changes no runner setting")
    }
}

private extension ManualMachinesSectionTests {
    func render(_ view: some View, size: NSSize, appearance: NSAppearance.Name) -> NSView {
        let host = NSHostingView(rootView: view.background(Color(nsColor: .windowBackgroundColor)))
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: appearance)
        window.isReleasedWhenClosed = false
        window.contentView = host
        windows.append(window)
        RunLoop.main.run(until: Date().addingTimeInterval(0.8))
        host.layoutSubtreeIfNeeded()
        return host
    }

    func snapshot(_ view: NSView, named name: String) throws {
        guard let directory = ProcessInfo.processInfo.environment["TARTELET_SETTINGS_SNAPSHOT_DIR"] else {
            return
        }
        let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        try png.write(to: URL(fileURLWithPath: directory).appending(component: "\(name).png"))
    }
}

@MainActor
private final class SyntheticManualHost: ManualMachineHost {
    var libraries: [String: [String: TartMachineState]] = [
        "/Example/runners": ["example-mac": .stopped, "example-linux": .stopped, "linux-base": .stopped],
        "/Example/qa": ["qa-desk-1": .running, "qa-desk-2": .stopped]
    ]

    func machines(inLibrary library: String) async throws -> [String: TartMachineState] {
        guard let machines = libraries[library] else {
            throw ManualMachineError.libraryUnavailable(library)
        }
        return machines
    }

    func spec(of id: ManualMachineID) async throws -> GuestSpec {
        id.name.contains("linux") ? GuestSpec(os: .linux, cpuCount: 4, memoryBytes: 8 << 30) : GuestSpec(os: .macOS, cpuCount: 4, memoryBytes: 8 << 30)
    }

    func runningGuests() async -> (tart: [ManualMachineID], other: [RunningGuest]) {
        (
            [ManualMachineID(library: "/Example/qa", name: "qa-desk-1"), ManualMachineID(library: "/Example/qa", name: "qa-desk-2")],
            [RunningGuest(vmDirectory: "process 1", spec: GuestSpec(os: .other, cpuCount: 6, memoryBytes: 8 << 30), displayName: "Desktop")]
        )
    }

    func clone(_ source: String, as id: ManualMachineID) async throws {
        libraries[id.library]?[id.name] = .stopped
    }

    func launch(_ id: ManualMachineID) async throws {}
    func requestShutdown(_ id: ManualMachineID, os: GuestOS?) async throws {}
    func bringForward(_ id: ManualMachineID) async throws {}
}

final class MemoryManualStore: ManualMachineStore, @unchecked Sendable {
    var list = ManualMachineList()
    func load() throws -> ManualMachineList { list }
    func save(_ list: ManualMachineList) throws { self.list = list }
}

final class RefusingAdmission: ManualMachineAdmission, @unchecked Sendable {
    func admitNow(slot: String, template: String) async throws -> AdmissionClaim {
        throw CapacityRefusal(reasons: [.memoryPressure(.warning)])
    }

    func release(_ claim: AdmissionClaim) async {}
}

private struct Names: VirtualMachineSourceNameRepository {
    func sourceNames() async throws -> [String] {
        ["example-mac", "example-linux", "linux-base", "dev-linux"]
    }
}

@MainActor
final class EmptyManualHost: ManualMachineHost {
    func machines(inLibrary library: String) async throws -> [String: TartMachineState] { [:] }
    func spec(of id: ManualMachineID) async throws -> GuestSpec { GuestSpec(os: .linux, cpuCount: 1, memoryBytes: 1 << 30) }
    func runningGuests() async -> (tart: [ManualMachineID], other: [RunningGuest]) { ([], []) }
    func clone(_ source: String, as id: ManualMachineID) async throws {}
    func launch(_ id: ManualMachineID) async throws {}
    func requestShutdown(_ id: ManualMachineID, os: GuestOS?) async throws {}
    func bringForward(_ id: ManualMachineID) async throws {}
}

extension ManualMachines {
    @MainActor
    static func none() -> ManualMachines {
        ManualMachines(host: EmptyManualHost(), store: MemoryManualStore(), admission: RefusingAdmission(), selectedLibrary: { "/Example/runners" }, reservedNames: { [] })
    }
}
