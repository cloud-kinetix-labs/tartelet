import AppKit
import GitHubDomain
import HistoryDomain
import SettingsData
import SettingsTestSupport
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
    private var defaults: UserDefaults?
    private var windows: [NSWindow] = []

    override func setUp() {
        super.setUp()
        suiteName = TestWorkspace.suiteName("CapacityReviewSheetTests")
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDown() {
        windows.forEach { $0.close() }
        windows = []
        defaults?.removePersistentDomain(forName: suiteName)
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
        let store = AppStorageSettingsStore(userDefaults: try XCTUnwrap(defaults))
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
                isPoolSettingsEnabled: { _ in true },
                manualMachines: .none()
            )
            .environment(SyntheticHistory.make())
            let host = render(view, size: NSSize(width: 650, height: 450), appearance: appearance)
            try snapshot(host, named: "virtual-machines-\(appearance == .aqua ? "light" : "dark")")
        }
        XCTAssertEqual(store[pool: .linux, \.numberOfVirtualMachines], 4, "showing the tab changes no setting")
    }

    /// Drives the sheet the app builds with in-process key events: no accessibility, no real cursor.
    func testReturnInTheAllocationReviewSavesBothCountsAndNothingElse() async throws {
        let store = AppStorageSettingsStore(userDefaults: try XCTUnwrap(defaults))
        store[pool: .macOS, \.virtualMachine] = .virtualMachine("example-mac")
        store[pool: .linux, \.virtualMachine] = .virtualMachine("example-linux")
        store[pool: .macOS, \.numberOfVirtualMachines] = 1
        store[pool: .linux, \.numberOfVirtualMachines] = 5
        let history = SyntheticHistory.make(days: 28)
        await history.load()
        let section = CapacityEstimateSection(
            settingsStore: store,
            readCapacity: { _ in CapacityEstimate.example.reading },
            maximumCounts: [.macOS: 2, .linux: 8]
        )
        let allocation = section.allocationReview(history)
        var used: [(Int, Int)] = []
        let sheet = CapacityReviewSheet(estimate: .example(counts: (1, 5)), tab: .history, allocation: allocation) { used.append(($0, $1)) }
            .environment(history)
        let host = render(sheet, size: NSSize(width: 600, height: 440), appearance: .aqua)

        await allocation.replay()
        guard case let .advised(advice) = allocation.phase else {
            return XCTFail("\(allocation.phase)")
        }
        XCTAssertEqual(advice.suggestion?.proposed, RunnerMix(macOS: 2, linux: 4), "\(advice.reasons)")
        await allocation.review()
        settle()
        try snapshot(host, named: "review-allocation-light")
        try snapshot(render(sheet, size: NSSize(width: 600, height: 440), appearance: .darkAqua), named: "review-allocation-dark")

        try await press(.escape, in: host)
        XCTAssertEqual(allocation.phase, .advised(advice), "Escape cancels the review, not the sheet")
        await allocation.review()
        settle()
        try await press(.return, in: host)
        let saved = AllocationReview.Phase.saved(RunnerMix(macOS: 2, linux: 4))
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while allocation.phase != saved, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(allocation.phase, saved, allocation.problem ?? "Return did not save the reviewed mix")
        XCTAssertEqual(store[pool: .macOS, \.numberOfVirtualMachines], 2)
        XCTAssertEqual(store[pool: .linux, \.numberOfVirtualMachines], 4)
        XCTAssertTrue(used.isEmpty, "the estimate's own Use stays out of the history section")
    }
}

private extension CapacityReviewSheetTests {
    enum Key: UInt16 {
        case `return` = 36
        case escape = 53

        var characters: String {
            self == .return ? "\r" : "\u{1b}"
        }
    }

    func press(_ key: Key, in view: NSView) async throws {
        let window = try XCTUnwrap(view.window)
        let event = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
            context: nil, characters: key.characters, charactersIgnoringModifiers: key.characters, isARepeat: false, keyCode: key.rawValue
        ))
        // SwiftUI registers the new default action after replacing the review buttons.
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while !window.performKeyEquivalent(with: event) {
            guard ContinuousClock.now < deadline else {
                return XCTFail("The review window did not accept \(key)")
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        settle()
    }

    func settle() {
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
    }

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

final class MemoryLogin: VirtualMachineSSHCredentialsStore {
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
        let roomy = StorageLocation(volume: "disk9s1", container: "disk9", containerFreeBytes: 4_000 * gib, volumeAvailableBytes: 4_000 * gib)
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
    /// Twenty-eight days that support moving 1 macOS + 5 Linux to 2 + 4: four bursts a day of two macOS
    /// jobs that one Mac runs back to back, and four or five Linux jobs that five slots run at once.
    static func make(days: Int) -> JobHistory {
        let now = Date(timeIntervalSince1970: 1_950_000_000)
        let start = now.addingTimeInterval(-Double(days) * 86_400)
        var ledger = JobHistoryLedger(host: "example-host", recordingSince: start.addingTimeInterval(-86_400))
        for pool in RunnerPool.allCases {
            ledger.record(LifecycleRecord(
                date: start.addingTimeInterval(-3_600),
                pool: pool,
                event: VirtualMachineLifecycleEvent(kind: .fleetStarted, slot: nil, template: "template")
            ))
        }
        var jobs: [JobRecord] = []
        func add(_ pool: RunnerPool, created: Date, wait: TimeInterval, duration: TimeInterval) {
            let id = jobs.count + 1
            jobs.append(JobRecord(
                repository: "example-org/app", jobID: id, runID: id, runAttempt: 1, workflow: "CI", pool: pool,
                ranHere: true, status: .completed, conclusion: "success", createdAt: created,
                startedAt: created.addingTimeInterval(wait), completedAt: created.addingTimeInterval(wait + duration),
                runnerName: "\(pool.rawValue)-runner"
            ))
        }
        for day in 0 ..< days {
            for (burst, hour) in [9.0, 12, 15, 18].enumerated() {
                let arrival = start.addingTimeInterval(Double(day) * 86_400 + hour * 3_600 + Double((day * 7 + burst * 13) % 90))
                add(.macOS, created: arrival, wait: 0, duration: 1_800)
                add(.macOS, created: arrival, wait: 1_860, duration: 1_800)
                for _ in 0 ..< (burst == 0 ? 5 : 4) {
                    add(.linux, created: arrival, wait: 0, duration: 1_200)
                }
            }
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

    static func make() -> JobHistory {
        let now = Date(timeIntervalSince1970: 1_950_000_000)
        let start = now.addingTimeInterval(-7 * 86_400)
        var ledger = JobHistoryLedger(host: "example-host", recordingSince: start)
        var jobs: [JobRecord] = []
        for pool in RunnerPool.allCases {
            ledger.record(LifecycleRecord(date: start, pool: pool, event: VirtualMachineLifecycleEvent(kind: .fleetStarted, slot: nil, template: "template")))
        }
        for index in 0 ..< 120 {
            let pool: RunnerPool = index % 3 == 0 ? .macOS : .linux
            let created = start.addingTimeInterval(Double(index) * 4_800)
            let wait = Double(30 + (index * 41) % 600)
            jobs.append(JobRecord(
                repository: "example-org/app", jobID: index, runID: index, runAttempt: 1, workflow: "CI", pool: pool,
                ranHere: true, status: .completed, conclusion: "success", createdAt: created,
                startedAt: created.addingTimeInterval(wait), completedAt: created.addingTimeInterval(wait + 900),
                runnerName: "\(pool.rawValue)-runner 1"
            ))
            let slot = "\(pool.rawValue)-\(index % 2 + 1)"
            let events: [(VirtualMachineLifecycleEvent.Kind, TimeInterval)] = [
                (.admitted, -60), (.started, 0), (.runnerLaunched, 35), (.exited, wait + 900), (.deleted, wait + 915)
            ]
            for (kind, offset) in events {
                ledger.record(LifecycleRecord(
                    date: created.addingTimeInterval(offset),
                    pool: pool,
                    event: VirtualMachineLifecycleEvent(kind: kind, slot: slot, template: "template")
                ))
            }
            ledger.recordResources(
                ResourceSample(
                    pressure: .normal,
                    swapUsedBytes: UInt64(index % 4) << 29,
                    cloneGrowthBytes: [pool: UInt64(4 + index % 8) << 30],
                    unmeasuredClones: 0
                ),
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
