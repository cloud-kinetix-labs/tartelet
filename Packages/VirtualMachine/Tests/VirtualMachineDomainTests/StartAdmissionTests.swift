import LoggingDomain
@testable import VirtualMachineDomain
import XCTest

final class StartAdmissionTests: XCTestCase {
    func testConcurrentStartsCannotClaimTheSameLastSlot() async throws {
        // Memory leaves room for exactly one more Linux guest.
        var snapshot = HostSnapshot.dedicated(guests: [.external("qa-1", .qaMac), .external("qa-2", .qaMac)])
        snapshot.physicalMemoryBytes = 32 * .gib
        let provider = FakeSnapshotProvider(snapshot, delay: true)
        let admission = HostCapacityAdmission(snapshotProvider: provider, logger: SilentLogger(), sleep: { _ in try await Task.sleep(for: .milliseconds(5)) })
        let first = Task { try await admission.admit(slot: "fleet-1") }
        let second = Task { try await admission.admit(slot: "fleet-2") }
        try await waitUntil { await !admission.reservedSlots.isEmpty }
        try await Task.sleep(for: .milliseconds(50))
        let reserved = await admission.reservedSlots
        XCTAssertEqual(reserved.count, 1)
        first.cancel()
        second.cancel()
        _ = await (first.result, second.result)
    }

    func testManualStartAndRunnerStartShareTheLastSlot() async throws {
        var snapshot = HostSnapshot.dedicated(guests: [.external("qa-1", .qaMac), .external("qa-2", .qaMac)])
        snapshot.physicalMemoryBytes = 32 * .gib
        let admission = HostCapacityAdmission(snapshotProvider: FakeSnapshotProvider(snapshot), logger: SilentLogger(), sleep: { _ in try await Task.sleep(for: .milliseconds(2)) })
        _ = try await admission.admitNow(slot: "dev-box", template: "dev-box")
        do {
            _ = try await admission.admitNow(slot: "other-box", template: "other-box")
            XCTFail("the second manual start must be refused")
        } catch let refusal as CapacityRefusal {
            XCTAssertFalse(refusal.reasons.isEmpty)
        }
        let runner = Task { try await admission.admit(slot: "fleet-1") }
        try await Task.sleep(for: .milliseconds(30))
        let reserved = await admission.reservedSlots
        XCTAssertEqual(reserved, ["dev-box"], "a runner waits while the manual guest holds the slot")
        runner.cancel()
        _ = await runner.result
    }

    // A manual claim is released as soon as Tart reports its guest running, which can land while another start reads the host.
    func testManualStartCountsAGuestReleasedWhileItReadTheHost() async throws {
        let (admission, provider, other) = try await startReadingWhileDevBoxIsReleased {
            try await $0.admitNow(slot: "other-box", template: "other-box")
        }
        do {
            _ = try await other.value
            XCTFail("the released guest is running and must still count")
        } catch is CapacityRefusal {}
        let reserved = await admission.reservedSlots
        XCTAssertEqual(reserved, [])
        let calls = await provider.calls
        XCTAssertEqual(calls, 3, "the read that overlapped the release is repeated")
    }

    func testRunnerStartCountsAGuestReleasedWhileItReadTheHost() async throws {
        let (admission, provider, runner) = try await startReadingWhileDevBoxIsReleased {
            try await $0.admit(slot: "fleet-1")
        }
        try await waitUntil {
            let reserved = await admission.reservedSlots
            let calls = await provider.calls
            return !reserved.isEmpty || calls >= 5
        }
        let reserved = await admission.reservedSlots
        XCTAssertEqual(reserved, [], "a runner waits while the released manual guest runs")
        runner.cancel()
        _ = await runner.result
    }

    func testManualStartIsRefusedAtOnceUnderPressure() async throws {
        var pressured = HostSnapshot.dedicated()
        pressured.memoryPressure = .critical
        let provider = FakeSnapshotProvider(pressured)
        let admission = HostCapacityAdmission(snapshotProvider: provider, logger: SilentLogger())
        do {
            _ = try await admission.admitNow(slot: "dev-box", template: "dev-box")
            XCTFail("a held host must refuse")
        } catch let refusal as CapacityRefusal {
            XCTAssertEqual(refusal.reasons, [.memoryPressure(.critical)])
        }
        let calls = await provider.calls
        XCTAssertEqual(calls, 1)
        let reserved = await admission.reservedSlots
        XCTAssertEqual(reserved, [])
    }

    func testHeldStartReportsReasonOnceAndAdmitsOnlyAfterStableRecovery() async throws {
        var pressured = HostSnapshot.dedicated()
        pressured.memoryPressure = .warning
        let provider = FakeSnapshotProvider(pressured)
        let reports = Recorder<[CapacityHoldReason]>()
        let admission = HostCapacityAdmission(snapshotProvider: provider, logger: SilentLogger(), sleep: { _ in try await Task.sleep(for: .milliseconds(2)) })
        let start = Task {
            try await admission.admit(slot: "fleet-1") { reports.append($0) }
        }
        try await waitUntil { await provider.calls >= 5 }
        XCTAssertEqual(reports.values, [[.memoryPressure(.warning)]])
        await provider.set(.dedicated())
        let callsAtRecovery = await provider.calls
        _ = try await start.value
        let callsAtAdmission = await provider.calls
        XCTAssertGreaterThanOrEqual(callsAtAdmission - callsAtRecovery, 2)
        let reserved = await admission.reservedSlots
        XCTAssertEqual(reserved, ["fleet-1"])
    }

    func testFlappingRecoveryDoesNotAdmit() async throws {
        var pressured = HostSnapshot.dedicated()
        pressured.memoryPressure = .critical
        let provider = FakeSnapshotProvider(pressured, script: [.dedicated()])
        let admission = HostCapacityAdmission(snapshotProvider: provider, logger: SilentLogger(), sleep: { _ in try await Task.sleep(for: .milliseconds(2)) })
        let start = Task { try await admission.admit(slot: "fleet-1") }
        // Snapshots: critical, normal (one good check), then critical again.
        try await waitUntil { await provider.calls >= 6 }
        let reserved = await admission.reservedSlots
        XCTAssertEqual(reserved, [])
        start.cancel()
        _ = await start.result
    }

    func testUnreadableSnapshotHoldsWithReason() async throws {
        let provider = FakeSnapshotProvider(.dedicated(), failure: "tart was not found")
        let reports = Recorder<[CapacityHoldReason]>()
        let admission = HostCapacityAdmission(snapshotProvider: provider, logger: SilentLogger(), sleep: { _ in try await Task.sleep(for: .milliseconds(2)) })
        let start = Task { try await admission.admit(slot: "fleet-1") { reports.append($0) } }
        try await waitUntil { !reports.values.isEmpty }
        XCTAssertEqual(reports.values.first, [.snapshotUnavailable("tart was not found")])
        start.cancel()
        _ = await start.result
    }

    func testReleaseFreesTheSlotForTheNextStart() async throws {
        var snapshot = HostSnapshot.dedicated()
        snapshot.physicalMemoryBytes = 16 * .gib
        let admission = HostCapacityAdmission(snapshotProvider: FakeSnapshotProvider(snapshot), logger: SilentLogger(), sleep: { _ in try await Task.sleep(for: .milliseconds(2)) })
        let first = try await admission.admit(slot: "fleet-1")
        let second = Task { try await admission.admit(slot: "fleet-2") }
        try await Task.sleep(for: .milliseconds(20))
        var reserved = await admission.reservedSlots
        XCTAssertEqual(reserved, ["fleet-1"])
        await admission.release(first)
        _ = try await second.value
        reserved = await admission.reservedSlots
        XCTAssertEqual(reserved, ["fleet-2"])
    }

    func testReplacementReusesItsOwnReservation() async throws {
        var snapshot = HostSnapshot.dedicated()
        snapshot.physicalMemoryBytes = 16 * .gib
        let admission = HostCapacityAdmission(snapshotProvider: FakeSnapshotProvider(snapshot), logger: SilentLogger(), sleep: { _ in try await Task.sleep(for: .milliseconds(2)) })
        try await admission.admit(slot: "fleet-1")
        try await admission.admit(slot: "fleet-1")
        let reserved = await admission.reservedSlots
        XCTAssertEqual(reserved, ["fleet-1"])
    }

    func testEveryCapacityCheckHandsItsSnapshotToTheObserverOnly() async throws {
        var pressured = HostSnapshot.dedicated()
        pressured.memoryPressure = .warning
        let observed = Recorder<MemoryPressure>()
        let provider = FakeSnapshotProvider(pressured)
        let admission = HostCapacityAdmission(
            snapshotProvider: provider,
            logger: SilentLogger(),
            sleep: { _ in try await Task.sleep(for: .milliseconds(2)) },
            observeSnapshot: { observed.append($0.memoryPressure) }
        )
        let start = Task { try await admission.admit(slot: "fleet-1") }
        try await waitUntil { await provider.calls >= 2 }
        await provider.set(.dedicated())
        _ = try await start.value
        let calls = await provider.calls
        XCTAssertEqual(observed.values.count, calls)
        XCTAssertEqual(observed.values.first, .warning)
        XCTAssertEqual(observed.values.suffix(2), [.normal, .normal])
        _ = try await admission.read(templates: [RunnerPool.macOS: "template"])
        XCTAssertEqual(observed.values.count, calls, "an estimate is not a start and is not sampled")
    }
}

private extension StartAdmissionTests {
    /// Room for one more Linux guest. A manual `dev-box` takes it, then `start` reads the host before `dev-box` runs,
    /// and `dev-box`'s claim is released while that read is in flight. Later reads see `dev-box` running.
    func startReadingWhileDevBoxIsReleased(
        _ start: @escaping @Sendable (HostCapacityAdmission) async throws -> AdmissionClaim
    ) async throws -> (HostCapacityAdmission, FakeSnapshotProvider, Task<AdmissionClaim, Error>) {
        var before = HostSnapshot.dedicated(guests: [.external("qa-1", .qaMac), .external("qa-2", .qaMac)])
        before.physicalMemoryBytes = 32 * .gib
        var running = before
        running.guests = .known([.external("qa-1", .qaMac), .external("qa-2", .qaMac), .managed("dev-box", .linux)])
        let provider = FakeSnapshotProvider(before)
        let admission = HostCapacityAdmission(snapshotProvider: provider, logger: SilentLogger(), sleep: { _ in try await Task.sleep(for: .milliseconds(2)) })
        let devBox = try await admission.admitNow(slot: "dev-box", template: "dev-box")
        await provider.hold()
        let task = Task { try await start(admission) }
        try await waitUntil { await provider.calls == 2 }
        await admission.release(devBox)
        await provider.set(running)
        await provider.resume()
        return (admission, provider, task)
    }
}

actor FakeSnapshotProvider: HostSnapshotProvider {
    private(set) var calls = 0
    private(set) var hostReads = 0
    private var current: HostSnapshot
    private var script: [HostSnapshot]
    private let fallbackTemplate: GuestSpec
    private let delay: Bool
    private let failure: String?

    init(
        _ snapshot: HostSnapshot,
        script: [HostSnapshot] = [],
        delay: Bool = false,
        failure: String? = nil,
        fallbackTemplate: GuestSpec = .linux
    ) {
        current = snapshot
        self.script = script
        self.fallbackTemplate = fallbackTemplate
        self.delay = delay
        self.failure = failure
    }

    func set(_ snapshot: HostSnapshot) {
        current = snapshot
    }

    private var isHeld = false

    /// Later reads take the host as it is when they start, then wait for `resume()`.
    func hold() {
        isHeld = true
    }

    func resume() {
        isHeld = false
    }

    /// Template specs by name; any other template uses the fallback.
    var templates: [String: GuestSpec] = [:]

    func setTemplates(_ templates: [String: GuestSpec]) {
        self.templates = templates
    }

    private var unreadable: Set<String> = []

    func setUnreadable(_ names: Set<String>) {
        unreadable = names
    }

    private var timedOut: Set<String> = []

    func setTimedOut(_ names: Set<String>) {
        timedOut = names
    }

    func guestSpec(template: String) async throws -> GuestSpec {
        guard !timedOut.contains(template) else {
            throw HostReadTimedOut(step: "tart get \(template)", timeout: .seconds(20), mayAwaitPermission: true)
        }
        guard !unreadable.contains(template) else {
            throw FakeError(message: "\(template) cannot be read")
        }
        return templates[template] ?? fallbackTemplate
    }

    func snapshot(template: String) async throws -> StartSnapshot {
        calls += 1
        let value = script.isEmpty || calls % 2 == 1 ? current : script[0]
        while isHeld {
            try await Task.sleep(for: .milliseconds(2))
        }
        if delay {
            try await Task.sleep(for: .milliseconds(10))
        }
        if let failure {
            throw FakeError(message: failure)
        }
        return StartSnapshot(host: value, template: templates[template] ?? fallbackTemplate)
    }

    func hostSnapshot() async throws -> HostSnapshot {
        hostReads += 1
        return current
    }
}

struct FakeError: Error, LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

struct SilentLogger: Logger {
    func info(_ message: String) {}
    func error(_ message: String) {}
}

final class Recorder<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [Value] = []

    var values: [Value] {
        lock.withLock { storage }
    }

    func append(_ value: Value) {
        lock.withLock { storage.append(value) }
    }
}

extension VirtualMachineStartAdmission {
    @discardableResult
    func admit(slot: String) async throws -> AdmissionClaim {
        try await admit(slot: slot, template: "fleet") { _ in }
    }

    @discardableResult
    func admit(slot: String, onHold: @escaping @Sendable ([CapacityHoldReason]) -> Void) async throws -> AdmissionClaim {
        try await admit(slot: slot, template: "fleet", onHold: onHold)
    }
}

func waitUntil(timeout: Duration = .seconds(5), _ condition: () async -> Bool) async throws {
    let deadline = ContinuousClock.now + timeout
    while !(await condition()) {
        guard ContinuousClock.now < deadline else {
            throw FakeError(message: "Timed out waiting for condition")
        }
        try await Task.sleep(for: .milliseconds(2))
    }
}
