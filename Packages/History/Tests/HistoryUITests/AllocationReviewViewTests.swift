import AppKit
import HistoryDomain
@testable import HistoryUI
import SwiftUI
import VirtualMachineDomain
import XCTest

/// Every allocation state at the settings window's content size and the capacity sheet's, light and dark.
/// With `TARTELET_HISTORY_SNAPSHOT_DIR` set, writes PNGs of synthetic data labelled as such.
@MainActor
final class AllocationReviewViewTests: XCTestCase {
    private let sizes = [NSSize(width: 650, height: 400), NSSize(width: 600, height: 340)]
    private let end = ISO8601DateFormatter().date(from: "2031-06-01T00:00:00Z")!

    private struct PhaseSample {
        let name: String
        let phase: AllocationReview.Phase
        let problem: String?
    }

    func testEveryStateFitsInLightAndDark() async throws {
        for sample in try await phases() {
            let name = sample.name
            for size in sizes {
                for appearance in [NSAppearance.Name.aqua, .darkAqua] {
                    let content = AllocationContent(phase: sample.phase, isWorking: false, problem: sample.problem) { _ in }
                    let fitted = NSHostingController(rootView: content).sizeThatFits(in: size)
                    XCTAssertLessThanOrEqual(fitted.width, size.width + 0.5, "\(name) \(size)")
                    XCTAssertLessThanOrEqual(fitted.height, size.height, "\(name) \(size)")
                    let host = NSHostingView(rootView: content.background(Color(nsColor: .windowBackgroundColor)))
                    host.appearance = NSAppearance(named: appearance)
                    host.frame = NSRect(origin: .zero, size: size)
                    host.layoutSubtreeIfNeeded()
                    try snapshot(host, named: "allocation-\(name)-\(Int(size.width))-\(appearance == .aqua ? "light" : "dark")")
                }
            }
        }
    }

    func testReasonsReadAsExplanations() {
        XCTAssertEqual(AllocationFormat.reason(.tie), "No other mix saves any wait; a tie keeps the current counts.")
        XCTAssertEqual(AllocationFormat.wait(.infinity), "never")
        XCTAssertEqual(AllocationFormat.gib(132 << 30), "132 GiB")
    }

    private func phases() async throws -> [PhaseSample] {
        var counts = RunnerMix(macOS: 1, linux: 5)
        var capacity = capacity()
        let valid = ledger(linuxExtraWait: 0)
        let model = AllocationReview(
            history: { AllocationHistory(ledger: valid, now: self.end) },
            currentCounts: { counts },
            limits: { [.macOS: 0 ... 2, .linux: 0 ... 8] },
            readCapacity: { capacity },
            save: { counts = $0 }
        )
        await model.replay()
        let suggestion = model.phase
        await model.review()
        let review = model.phase
        capacity = self.capacity(vmFreeBytes: 130 << 30)
        await model.confirm()
        let blocked = model.phase
        capacity = self.capacity()
        await model.confirm()
        let saved = model.phase

        let short = ledger(linuxExtraWait: 987, days: 27 ..< 28, recordAvailability: false)
        let withheld = AllocationAdvisor().advise(
            AllocationHistory(ledger: short, now: end),
            current: RunnerMix(macOS: 4, linux: 3),
            limits: [.macOS: 0 ... 2, .linux: 0 ... 8],
            fit: self.capacity().fit
        )
        let full = AllocationAdvisor().advise(
            AllocationHistory(ledger: ledger(linuxExtraWait: 987), now: end),
            current: RunnerMix(macOS: 1, linux: 5),
            limits: [.macOS: 0 ... 2, .linux: 0 ... 8],
            fit: self.capacity().fit
        )
        XCTAssertNotNil({ if case let .advised(advice) = suggestion { advice.suggestion } else { nil } }())
        XCTAssertEqual(saved, .saved(RunnerMix(macOS: 2, linux: 4)))
        return [
            PhaseSample(name: "insufficient", phase: .advised(withheld), problem: nil),
            PhaseSample(name: "baseline-miss", phase: .advised(full), problem: nil),
            PhaseSample(name: "suggestion", phase: suggestion, problem: nil),
            PhaseSample(name: "review", phase: review, problem: nil),
            PhaseSample(name: "review-blocked", phase: blocked, problem: nil),
            PhaseSample(name: "save-failed", phase: review, problem: "The counts were not saved: synthetic failure"),
            PhaseSample(name: "saved", phase: saved, problem: nil)
        ]
    }

    /// Invented bursts of jobs: four a day of two macOS and four or five Linux jobs. No real data.
    private func ledger(linuxExtraWait: TimeInterval, days: Range<Int> = 0 ..< 28, recordAvailability: Bool = true) -> JobHistoryLedger {
        let start = end.addingTimeInterval(-28 * 86_400)
        var ledger = JobHistoryLedger(host: "example-host", recordingSince: recordAvailability ? start.addingTimeInterval(-86_400) : end)
        for pool in RunnerPool.allCases where recordAvailability {
            let started = VirtualMachineLifecycleEvent(kind: .fleetStarted, slot: nil, template: "template")
            ledger.record(LifecycleRecord(date: start.addingTimeInterval(-3_600), pool: pool, event: started))
        }
        var jobs: [JobRecord] = []
        var id = 0
        for day in days {
            for (hour, linuxCount) in [(9.0, 5), (12, 4), (15, 4), (18, 4)] {
                let arrival = start.addingTimeInterval(Double(day) * 86_400 + hour * 3_600 + Double(day % 7) * 13)
                for (pool, count, duration, slots) in [(RunnerPool.macOS, 2, 1_800.0, 1), (.linux, linuxCount, 1_200.0, 5)] {
                    for index in 0 ..< count {
                        id += 1
                        let wait = Double(index / slots) * (duration + 60) + (pool == .linux ? linuxExtraWait : 0)
                        jobs.append(JobRecord(
                            repository: "example-org/app", jobID: id, runID: id, runAttempt: 1, workflow: "CI", pool: pool, ranHere: true,
                            status: .completed, conclusion: "success", createdAt: arrival, startedAt: arrival + wait,
                            completedAt: arrival + wait + duration, runnerName: "\(pool.rawValue)-template-1"
                        ))
                    }
                }
            }
        }
        ledger.upsert(jobs)
        let covered = DateInterval(start: days.count < 28 ? end.addingTimeInterval(-86_400) : start, end: end)
        let outcome: ImportOutcome = days.count < 28 ? .partial([RepositoryProblem(repository: "example-org/app", kind: .truncated)]) : .complete
        ledger.apply(JobImport(date: end, jobs: [], covered: ["example-org/app": covered], outcome: outcome))
        return ledger
    }

    private func capacity(vmFreeBytes: UInt64 = 1 << 40) -> AllocationCapacity {
        let gib = UInt64(1) << 30
        let disk = StorageLocation(volume: "vm", container: "vm-disk", containerFreeBytes: vmFreeBytes, volumeAvailableBytes: vmFreeBytes)
        let startup = StorageLocation(volume: "startup", container: "startup-disk", containerFreeBytes: 500 * gib, volumeAvailableBytes: 500 * gib)
        let linux = GuestSpec(os: .linux, cpuCount: 2, memoryBytes: 4 * gib)
        return AllocationCapacity(
            policy: CapacityPolicy(),
            snapshot: HostSnapshot(
                physicalCPUCount: 18, physicalMemoryBytes: 36 * gib, memoryPressure: .normal, guests: .known([]),
                storage: [.virtualMachines: disk, .cache: disk, .startup: startup], managedVirtualMachinesDirectory: "/vms"
            ),
            templates: [.macOS: GuestSpec(os: .macOS, cpuCount: 3, memoryBytes: 4 * gib), .linux: linux],
            committed: []
        )
    }

    private func snapshot(_ view: NSView, named name: String) throws {
        guard let directory = ProcessInfo.processInfo.environment["TARTELET_HISTORY_SNAPSHOT_DIR"] else {
            return
        }
        let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        try png.write(to: URL(fileURLWithPath: directory).appending(component: "synthetic-\(name).png"))
    }
}
