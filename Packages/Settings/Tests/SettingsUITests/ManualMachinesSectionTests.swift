import AppKit
import SettingsData
import SettingsTestSupport
@testable import SettingsUI
import SwiftUI
import VirtualMachineDomain
import VirtualMachineTestSupport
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

    func testUnreadableOSNoteAppearsInPopulatedAndEmptyPickers() async throws {
        let host = FakeManualHost()
        host.unreadableSpecs = [ManualMachineID(library: "/Example/runners", name: "broken-os")]
        let machines = ManualMachines(
            host: host, store: FakeManualStore(), admission: FakeManualAdmission(),
            selectedLibrary: { "/Example/runners" }, reservedNames: { [] }
        )
        let readable = await machines.runnerTemplates(named: ["working"])
        let templates = await machines.runnerTemplates(named: ["working", "broken-os"])
        XCTAssertEqual(templates.names(for: .macOS), ["working"])
        XCTAssertEqual(templates.names(for: .linux), [])

        for pool in [RunnerPool.macOS, .linux] {
            func picker(_ library: RunnerTemplates) -> VirtualMachinePicker {
                VirtualMachinePicker(
                    selection: .constant(pool == .macOS ? .virtualMachine("working") : .unknown),
                    pool: pool, templates: library, isRefreshing: false, isPickerEnabled: true
                )
            }
            let view = try await render(picker(templates), appearance: .aqua)
            try snapshot(view, named: "unreadable-\(pool.title)")
            let withoutNote = NSHostingView(rootView: picker(readable))
            XCTAssertGreaterThan(view.fittingSize.height, withoutNote.fittingSize.height, "\(pool.title) should show the unreadable OS note")
        }
    }

    func testRefreshingTemplatesPreservesMismatchedAndMissingSelections() async throws {
        let suite = TestWorkspace.suiteName("ManualMachinesSectionTests")
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = AppStorageSettingsStore(userDefaults: defaults)
        store[pool: .macOS, \.virtualMachine] = .virtualMachine("missing")
        store[pool: .linux, \.virtualMachine] = .virtualMachine("example-mac")
        let view = VirtualMachineSettingsView(
            settingsStore: store,
            credentialsStores: [.macOS: MemoryLogin(""), .linux: MemoryLogin("")],
            virtualMachinesSourceNameRepository: Names(),
            maximumLinuxCount: 18,
            readCapacity: { _ in CapacityEstimate.example.reading },
            isSettingsEnabled: true,
            isPoolSettingsEnabled: { _ in true },
            manualMachines: .none()
        )
        .environment(SyntheticHistory.make())
        _ = try await render(view, appearance: .aqua)
        XCTAssertEqual(store[pool: .macOS, \.virtualMachine], .virtualMachine("missing"))
        XCTAssertEqual(store[pool: .linux, \.virtualMachine], .virtualMachine("example-mac"))
    }

    func testManualVMsSitBelowThePoolsWithStatusOwnershipAndReasons() async throws {
        let suite = TestWorkspace.suiteName("ManualMachinesSectionTests")
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let host = FakeManualHost.synthetic()
        let machines = ManualMachines(
            host: host, store: FakeManualStore(), admission: FakeManualAdmission(refusal: [.memoryPressure(.warning)]),
            selectedLibrary: { "/Example/runners" }, reservedNames: { ["example-mac", "example-linux"] }
        )
        await machines.refresh()
        try await machines.createCopy(of: "linux-base", named: "dev-linux")
        try await machines.addReference(library: "/Example/offline", name: "old-desk")
        host.libraries["/Example/offline"] = nil
        await machines.refresh()
        XCTAssertEqual(machines.machines.map(\.id.name), ["dev-linux", "old-desk", "qa-desk-1", "qa-desk-2"])
        XCTAssertEqual(machines.machine(ManualMachineID(library: "/Example/offline", name: "old-desk"))?.state, .libraryUnavailable)
        XCTAssertEqual(machines.otherGuests.map(\.displayName), ["Desktop"])
        XCTAssertNil(machines.machine(ManualMachineID(library: "/Example/qa", name: "qa-desk-1"))?.unavailableReason(.open))
        XCTAssertNotNil(machines.machine(ManualMachineID(library: "/Example/qa", name: "qa-desk-1"))?.unavailableReason(.shutDown))
        // The app's own reader: with no readable template it returns the host and no template, so no fit is invented.
        let admission = HostCapacityAdmission(snapshotProvider: ExampleHostSnapshots(), logger: SilentLogger())
        let reading = try await admission.read(templates: [:])
        XCTAssertEqual(reading.templates, [:])
        XCTAssertEqual(reading.snapshot, CapacityEstimate.example.reading.snapshot)
        XCTAssertEqual(reading.committed, [])
        let counts = [RunnerPool.macOS: 1, .linux: 0]
        let estimate = CapacityEstimate(reading: reading, counts: counts, maximumCounts: [.macOS: 2, .linux: 18])
        XCTAssertNil(estimate.decision, "no guest count is invented without a template")

        for scenario in ["pools", "no-templates"] {
            let store = settingsStore(for: scenario, in: defaults)
            for appearance in [NSAppearance.Name.aqua, .darkAqua] {
                let view = VirtualMachineSettingsView(
                    settingsStore: store,
                    credentialsStores: [.macOS: MemoryLogin(""), .linux: MemoryLogin("")],
                    virtualMachinesSourceNameRepository: Names(),
                    maximumLinuxCount: 18,
                    readCapacity: { try await admission.read(templates: $0) },
                    isSettingsEnabled: true,
                    isPoolSettingsEnabled: { _ in true },
                    manualMachines: machines
                )
                .environment(SyntheticHistory.make())
                try await snapshotTopAndScrolled(view, appearance: appearance, named: "manual-vms-\(scenario)-\(appearance == .aqua ? "light" : "dark")")
            }
        }
        XCTAssertEqual(
            AppStorageSettingsStore(userDefaults: defaults)[pool: .linux, \.numberOfVirtualMachines],
            4,
            "showing manual VMs changes no runner setting"
        )
    }

    func testSummaryShowsTheHostAndAsksForATemplateWhenNoneIsReadable() {
        let maximumCounts = [RunnerPool.macOS: 2, .linux: 18]
        let gib = CapacityEstimate.gib
        var reading = CapacityEstimate.example.reading
        reading.templates = [:]
        // Below 1,000 GiB, so the expected text does not depend on the locale's grouping separator.
        reading.snapshot.storage = reading.snapshot.storage.mapValues { location in
            StorageLocation(
                volume: location.volume,
                container: location.container,
                containerFreeBytes: 900 * gib,
                volumeAvailableBytes: 900 * gib
            )
        }
        let qaMac = GuestSpec(os: .macOS, cpuCount: 4, memoryBytes: 8 * gib)
        reading.snapshot.guests = .known([RunningGuest(vmDirectory: "/example/qa-1", spec: qaMac)])
        func label(counts: [RunnerPool: Int], committed: [ManagedGuest] = []) -> CapacitySummaryLabel {
            var reading = reading
            reading.committed = committed
            return CapacitySummaryLabel(estimate: CapacityEstimate(reading: reading, counts: counts, maximumCounts: maximumCounts))
        }
        let host = "Guests now use 4 of 14 cores and 8 GiB of 24 GiB memory · 900 GiB free on the shared drive"
        for counts in [[RunnerPool.macOS: 1, .linux: 0], [.macOS: 0, .linux: 0]] {
            XCTAssertEqual(label(counts: counts).headline, L10n.Settings.Capacity.noTemplate)
            XCTAssertEqual(label(counts: counts).details, [host], "the host is shown whatever counts are saved")
        }

        reading.snapshot.guests = .unknown("a QEMU guest could not be read")
        let unknownGuests = label(counts: [.macOS: 1, .linux: 0]).details.first
        XCTAssertEqual(unknownGuests, "18 cores · 36 GiB memory · memory pressure normal")
        reading.snapshot.guests = .known([])

        // A running guest that already covers its pool's count must not turn the missing template into a green fit.
        let linux = GuestSpec(os: .linux, cpuCount: 2, memoryBytes: 4 * gib)
        let covered = label(counts: [.macOS: 0, .linux: 1], committed: [ManagedGuest(name: "linux-1", spec: linux)])
        XCTAssertEqual(covered.headline, L10n.Settings.Capacity.noTemplate)
        XCTAssertEqual(covered.details, ["Guests now use 2 of 14 cores and 4 GiB of 24 GiB memory · 900 GiB free on the shared drive"])

        var oneTemplate = CapacityEstimate.example.reading
        oneTemplate.templates[.linux] = nil
        let twoLinux = CapacityEstimate(reading: oneTemplate, counts: [.macOS: 1, .linux: 2], maximumCounts: maximumCounts)
        let missingLinux = CapacitySummaryLabel(estimate: twoLinux)
        XCTAssertEqual(
            missingLinux.headline,
            L10n.Settings.Capacity.templateMissing("Linux"),
            "a pool that alone lacks a template keeps its message"
        )
        XCTAssertEqual(missingLinux.details, [])
    }
}

private extension ManualMachinesSectionTests {
    func settingsStore(for scenario: String, in defaults: UserDefaults) -> AppStorageSettingsStore {
        let store = AppStorageSettingsStore(userDefaults: defaults)
        if scenario == "pools" {
            store[pool: .macOS, \.virtualMachine] = .virtualMachine("example-mac")
            store[pool: .linux, \.virtualMachine] = .virtualMachine("example-linux")
            store[pool: .macOS, \.numberOfVirtualMachines] = 2
            store[pool: .linux, \.numberOfVirtualMachines] = 4
        } else {
            store[pool: .macOS, \.virtualMachine] = .unknown
            store[pool: .linux, \.virtualMachine] = .unknown
            store.tartHomeFolderURL = URL(fileURLWithPath: "/Volumes/Example External Drive/Virtual Machines/Tartelet/tart-home")
        }
        return store
    }

    func snapshotTopAndScrolled(_ view: some View, appearance: NSAppearance.Name, named name: String) async throws {
        let host = try await render(view, appearance: appearance)
        XCTAssertEqual(host.bounds.size, NSSize(width: 650, height: 450))
        try snapshot(host, named: "\(name)-top")
        let scroll = try XCTUnwrap(scrollView(in: host))
        let documentHeight = scroll.documentView?.bounds.height ?? 0
        XCTAssertGreaterThan(documentHeight, scroll.contentView.bounds.height, "rows below the fold are reached by scrolling")
        let flipped = scroll.documentView?.isFlipped ?? true
        scroll.contentView.scroll(to: NSPoint(x: 0, y: flipped ? documentHeight - scroll.contentView.bounds.height : 0))
        scroll.reflectScrolledClipView(scroll.contentView)
        try await Task.sleep(for: .milliseconds(300))
        try snapshot(host, named: "\(name)-scrolled")
    }

    /// A real 650 × 450 window. Waits with Task.sleep, not RunLoop.run, so main-actor tasks such as the estimate settle.
    func render(_ view: some View, appearance: NSAppearance.Name) async throws -> NSView {
        let host = NSHostingView(rootView: view.background(Color(nsColor: .windowBackgroundColor)))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 650, height: 450), styleMask: [.titled], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: appearance)
        window.isReleasedWhenClosed = false
        window.contentView = host
        windows.append(window)
        try await Task.sleep(for: .seconds(1.5))
        host.layoutSubtreeIfNeeded()
        return host
    }

    func scrollView(in view: NSView) -> NSScrollView? {
        if let scroll = view as? NSScrollView, (scroll.documentView?.bounds.height ?? 0) > 200 {
            return scroll
        }
        return view.subviews.lazy.compactMap { self.scrollView(in: $0) }.first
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

extension FakeManualHost {
    /// Two pools' templates, a QA library with one running desk, an offline library and a QEMU desktop.
    static func synthetic() -> FakeManualHost {
        let host = FakeManualHost()
        host.libraries = [
            "/Example/runners": ["example-mac": .stopped, "example-linux": .stopped, "linux-base": .stopped],
            "/Example/qa": ["qa-desk-1": .running, "qa-desk-2": .stopped],
            "/Example/offline": ["old-desk": .stopped]
        ]
        host.running = [ManualMachineID(library: "/Example/qa", name: "qa-desk-1"), ManualMachineID(library: "/Example/qa", name: "qa-desk-2")]
        host.otherGuests = [RunningGuest(vmDirectory: "process 1", spec: GuestSpec(os: .other, cpuCount: 6, memoryBytes: 8 << 30), displayName: "Desktop")]
        let linux = GuestSpec(os: .linux, cpuCount: 4, memoryBytes: 8 << 30)
        host.specs = ["example-linux": linux, "linux-base": linux, "dev-linux": linux]
        return host
    }
}

private struct Names: VirtualMachineSourceNameRepository {
    func sourceNames() async throws -> [String] {
        ["example-mac", "example-linux", "linux-base", "dev-linux"]
    }
}

extension ManualMachines {
    @MainActor
    static func none() -> ManualMachines {
        ManualMachines(
            host: FakeManualHost(),
            store: FakeManualStore(),
            admission: FakeManualAdmission(),
            selectedLibrary: { "/Example/runners" },
            reservedNames: { [] }
        )
    }
}
