import AppKit
import GitHubDomain
import HistoryDomain
import SettingsData
@testable import SettingsUI
import SwiftUI
import VirtualMachineDomain
import XCTest

/// Hosts the real Virtual Machines tab and review sheet with an isolated settings suite, in-memory
/// SSH logins and an offline history. Nothing reads GitHub, the Keychain or Tart, and no guest is
/// started. With `TARTELET_SETTINGS_SNAPSHOT_DIR` set, writes light and dark PNGs.
@MainActor
final class CapacityReviewSheetTests: XCTestCase {
    private var suiteName = ""
    private var defaults: UserDefaults!
    private var windows: [NSWindow] = []

    override func setUp() {
        super.setUp()
        suiteName = "CapacityReviewSheetTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDown() {
        windows.forEach { $0.close() }
        windows = []
        defaults.removePersistentDomain(forName: suiteName)
        super.tearDown()
    }

    func testHistoryIsTheFourthSection() {
        XCTAssertEqual(CapacityReviewTab.allCases, [.overview, .memory, .storage, .history])
        XCTAssertEqual(CapacityReviewTab.history.title, "History")
    }

    func testHistorySectionRendersInsideTheSheetInLightAndDark() throws {
        let history = SyntheticHistory.make()
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            let sheet = CapacityReviewSheet(estimate: .example, tab: .history) { _, _ in }
                .environment(history)
            let host = render(sheet, size: NSSize(width: 600, height: 440), appearance: appearance)
            XCTAssertEqual(host.fittingSize.width, 600, accuracy: 1, "the sheet keeps its fixed width")
            XCTAssertEqual(host.fittingSize.height, 440, accuracy: 1, "the History section scrolls inside the fixed sheet")
            try snapshot(host, named: "review-history-\(appearance == .aqua ? "light" : "dark")")
        }
    }

    func testVirtualMachinesTabRendersAtTheSettingsWindowSize() throws {
        let store = AppStorageSettingsStore(userDefaults: defaults)
        store[pool: .macOS, \.virtualMachine] = .virtualMachine("example-mac")
        store[pool: .linux, \.virtualMachine] = .virtualMachine("example-linux")
        store[pool: .macOS, \.numberOfVirtualMachines] = 2
        store[pool: .linux, \.numberOfVirtualMachines] = 4
        let logins: [RunnerPool: VirtualMachineSSHCredentialsStore] = [.macOS: MemoryLogin("admin"), .linux: MemoryLogin("runner")]
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            let view = VirtualMachineSettingsView(
                settingsStore: store,
                credentialsStores: logins,
                virtualMachinesSourceNameRepository: FixedNames(),
                maximumLinuxCount: 18,
                readCapacity: { _ in CapacityEstimate.example.reading },
                isSettingsEnabled: true,
                isPoolSettingsEnabled: { _ in true }
            )
            .environment(SyntheticHistory.make())
            let host = render(view, size: NSSize(width: 650, height: 450), appearance: appearance)
            try snapshot(host, named: "virtual-machines-\(appearance == .aqua ? "light" : "dark")")
        }
        XCTAssertEqual(store[pool: .linux, \.numberOfVirtualMachines], 4, "showing the tab changes no setting")
    }
}

private extension CapacityReviewSheetTests {
    /// Lays the view out in a window and lets its tasks (history load, capacity read) settle.
    func render(_ view: some View, size: NSSize, appearance: NSAppearance.Name) -> NSHostingView<some View> {
        let host = NSHostingView(rootView: view.background(Color(nsColor: .windowBackgroundColor)))
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: appearance)
        window.isReleasedWhenClosed = false
        window.contentView = host
        windows.append(window)
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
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

private final class MemoryLogin: VirtualMachineSSHCredentialsStore {
    var username: String?
    var password: String?

    init(_ username: String) {
        self.username = username
        password = "example"
    }

    func setUsername(_ username: String?) {
        self.username = username
    }

    func setPassword(_ password: String?) {
        self.password = password
    }
}

private struct FixedNames: VirtualMachineSourceNameRepository {
    func sourceNames() async throws -> [String] {
        ["example-mac", "example-linux"]
    }
}

extension CapacityEstimate {
    static let gib: UInt64 = 1 << 30

    /// The ticket's illustrative host: 18 cores and 36 GiB, Mac 3 cores and 4 GiB, Linux 2 cores and 4 GiB.
    static var example: CapacityEstimate {
        example(counts: (2, 4))
    }

    static func example(counts: (Int, Int)) -> CapacityEstimate {
        let roomy = StorageLocation(volume: "disk9s1", container: "disk9", containerFreeBytes: 4000 * gib, volumeAvailableBytes: 4000 * gib)
        let mac = GuestSpec(os: .macOS, cpuCount: 3, memoryBytes: 4 * gib)
        let linux = GuestSpec(os: .linux, cpuCount: 2, memoryBytes: 4 * gib)
        return CapacityEstimate(
            reading: HostCapacityReading(
                policy: CapacityPolicy(),
                snapshot: HostSnapshot(
                    physicalCPUCount: 18,
                    physicalMemoryBytes: 36 * gib,
                    memoryPressure: .normal,
                    guests: .known([]),
                    storage: [.virtualMachines: roomy, .cache: roomy, .startup: roomy],
                    managedVirtualMachinesDirectory: "/example/vms",
                    template: linux,
                    swapUsedBytes: gib
                ),
                templates: [.macOS: mac, .linux: linux],
                committed: []
            ),
            counts: [.macOS: counts.0, .linux: counts.1],
            maximumCounts: [.macOS: 2, .linux: 18]
        )
    }
}

/// Invented history for renders: no real repository, host, job or timing.
@MainActor
enum SyntheticHistory {
    static func make() -> JobHistory {
        let now = Date(timeIntervalSince1970: 1_950_000_000)
        let start = now.addingTimeInterval(-7 * 86400)
        var ledger = JobHistoryLedger(host: "example-host", recordingSince: start)
        var jobs: [JobRecord] = []
        for pool in RunnerPool.allCases {
            ledger.record(LifecycleRecord(date: start, pool: pool, event: VirtualMachineLifecycleEvent(kind: .fleetStarted, slot: nil, template: "template")))
        }
        for index in 0 ..< 120 {
            let pool: RunnerPool = index % 3 == 0 ? .macOS : .linux
            let created = start.addingTimeInterval(Double(index) * 4800)
            let wait = Double(30 + (index * 41) % 600)
            jobs.append(JobRecord(
                repository: "example-org/app", jobID: index, runID: index, runAttempt: 1, workflow: "CI", pool: pool,
                ranHere: true, status: .completed, conclusion: "success", createdAt: created,
                startedAt: created.addingTimeInterval(wait), completedAt: created.addingTimeInterval(wait + 900),
                runnerName: "\(pool.rawValue)-runner 1"
            ))
            let slot = "\(pool.rawValue)-\(index % 2 + 1)"
            for (kind, offset) in [(VirtualMachineLifecycleEvent.Kind.admitted, -60.0), (.started, 0), (.runnerLaunched, 35), (.exited, wait + 900), (.deleted, wait + 915)] {
                ledger.record(LifecycleRecord(date: created.addingTimeInterval(offset), pool: pool, event: VirtualMachineLifecycleEvent(kind: kind, slot: slot, template: "template")))
            }
            ledger.recordResources(
                ResourceSample(pressure: .normal, swapUsedBytes: UInt64(index % 4) << 29, cloneGrowthBytes: [pool: UInt64(4 + index % 8) << 30], unmeasuredClones: 0),
                at: created
            )
        }
        ledger.upsert(jobs)
        ledger.apply(JobImport(date: now, jobs: [], covered: ["example-org/app": DateInterval(start: start, end: now)], outcome: .complete))
        return JobHistory(
            host: "example-host",
            store: FixedStore(ledger: ledger),
            client: OfflineClient(),
            runnerScope: { .organization },
            routing: { [] },
            now: { now }
        )
    }
}

private struct FixedStore: JobHistoryStore {
    let ledger: JobHistoryLedger

    func load() async throws -> JobHistoryLedger? {
        ledger
    }

    func save(_ ledger: JobHistoryLedger) async throws {}
}

private struct OfflineClient: GitHubJobHistoryClient {
    struct Offline: Error {}

    func getHistoryAccessToken(runnerScope: GitHubRunnerScope) async throws -> GitHubAppAccessToken {
        throw Offline()
    }

    func getRepositories(with token: GitHubAppAccessToken, runnerScope: GitHubRunnerScope, page: Int) async throws -> GitHubPage<String> {
        throw Offline()
    }

    func getWorkflowRunIDs(with token: GitHubAppAccessToken, repository: String, createdSince: Date, page: Int) async throws -> GitHubPage<Int> {
        throw Offline()
    }

    func getJobs(with token: GitHubAppAccessToken, repository: String, runID: Int, page: Int) async throws -> GitHubPage<GitHubWorkflowJob> {
        throw Offline()
    }
}
