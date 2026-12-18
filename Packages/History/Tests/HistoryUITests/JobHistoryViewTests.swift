import AppKit
import HistoryDomain
@testable import HistoryUI
import SwiftUI
import VirtualMachineDomain
import XCTest

/// Lays the pane out at the settings window's content size in both appearances. With
/// `TARTELET_HISTORY_SNAPSHOT_DIR` set, also writes PNGs of synthetic data for review.
@MainActor
final class JobHistoryViewTests: XCTestCase {
    /// The capacity review sheet's width, where the pane scrolls between the fixed picker and footer.
    /// The height leaves room for every row and a few gaps; more gaps scroll.
    private let sizes = [NSSize(width: 600, height: 560)]

    func testEveryStateFitsTheReviewSheetInLightAndDark() throws {
        for (name, report) in try reports() {
            for size in sizes {
            for appearance in [NSAppearance.Name.aqua, .darkAqua] {
                let content = JobHistoryContent(report: report, isImporting: false, storageProblem: nil) {}
                let fitted = NSHostingController(rootView: content).sizeThatFits(in: size)
                XCTAssertLessThanOrEqual(fitted.width, size.width, name)
                XCTAssertLessThanOrEqual(fitted.height, size.height, name)
                let host = NSHostingView(rootView: content.background(Color(nsColor: .windowBackgroundColor)))
                host.appearance = NSAppearance(named: appearance)
                host.frame = NSRect(origin: .zero, size: size)
                host.layoutSubtreeIfNeeded()
                try snapshot(host, named: "\(name)-\(Int(size.width))-\(appearance == .aqua ? "light" : "dark")")
            }
            }
        }
    }

    func testResourceLineSaysSampledAndNamesWhatIsUnknown() {
        XCTAssertTrue(HistoryFormat.resources(nil).contains("no samples yet"))
        var ledger = JobHistoryLedger(host: "example-host", recordingSince: Date(timeIntervalSince1970: 0))
        ledger.recordResources(
            ResourceSample(pressure: .warning, swapUsedBytes: nil, cloneGrowthBytes: [.macOS: 3 << 30], unmeasuredClones: 1),
            at: Date(timeIntervalSince1970: 3_600)
        )
        let text = HistoryFormat.resources(JobHistoryReport(ledger: ledger, now: Date(timeIntervalSince1970: 7_200)).resources)
        XCTAssertEqual(
            text,
            "Highest of 1 samples at starts, not complete peaks: pressure warning · swap unread · largest clone growth "
                + "macOS 3.0 GiB, Linux unmeasured. 1 running clone readings could not be measured."
        )
    }

    func testFormatsMatchTheSampleNotation() {
        XCTAssertEqual(HistoryFormat.wait(274), "4m 34s")
        XCTAssertEqual(HistoryFormat.wait(1_303), "21m 43s")
        XCTAssertEqual(HistoryFormat.wait(nil), "—")
        XCTAssertEqual(HistoryFormat.hours(21_276), "5.91")
        XCTAssertEqual(HistoryFormat.span(3.9 * 3_600), "3.9 hours")
    }

    private func reports() throws -> [(String, JobHistoryReport)] {
        let now = ISO8601DateFormatter().date(from: "2031-05-06T12:00:00Z")!
        let empty = JobHistoryLedger(host: "example-host", recordingSince: now)
        return [
            ("synthetic", JobHistoryReport(ledger: syntheticLedger(now: now), now: now)),
            ("new-installation", JobHistoryReport(ledger: empty, now: now))
        ]
    }

    /// Fourteen days of invented jobs for both pools; no real repository, host or timing.
    private func syntheticLedger(now: Date) -> JobHistoryLedger {
        let start = now.addingTimeInterval(-14 * 86_400)
        var ledger = JobHistoryLedger(host: "example-host", recordingSince: start)
        let jobs = syntheticJobs(from: start)
        ledger.upsert(jobs)
        for pool in RunnerPool.allCases {
            ledger.record(LifecycleRecord(date: start, pool: pool, event: VirtualMachineLifecycleEvent(kind: .fleetStarted, slot: nil, template: "template")))
        }
        for job in jobs where job.ranHere {
            let slot = "guest-\(job.jobID)"
            let exited = job.completedAt ?? job.createdAt
            for (kind, date) in [
                (VirtualMachineLifecycleEvent.Kind.admitted, job.createdAt.addingTimeInterval(-40)),
                (.started, job.createdAt),
                (.runnerLaunched, job.createdAt.addingTimeInterval(Double(30 + job.jobID % 20))),
                (.exited, exited),
                (.deleted, exited.addingTimeInterval(12))
            ] {
                let event = VirtualMachineLifecycleEvent(kind: kind, slot: slot, template: "template")
                ledger.record(LifecycleRecord(date: date, pool: job.pool ?? .linux, event: event))
            }
        }
        for hour in 0 ..< 14 * 24 where hour % 5 == 0 {
            ledger.recordResources(
                ResourceSample(
                    pressure: hour % 45 == 0 ? .warning : .normal,
                    swapUsedBytes: UInt64(hour % 7) << 29,
                    cloneGrowthBytes: [.macOS: UInt64(8 + hour % 9) << 30, .linux: UInt64(3 + hour % 5) << 30],
                    unmeasuredClones: 0
                ),
                at: start.addingTimeInterval(Double(hour) * 3_600)
            )
        }
        ledger.apply(JobImport(
            date: now,
            jobs: [],
            covered: ["example-org/app": DateInterval(start: start, end: now)],
            outcome: .complete
        ))
        return ledger
    }

    private func syntheticJobs(from start: Date) -> [JobRecord] {
        var jobs: [JobRecord] = []
        for index in 0 ..< 400 {
            let created = start.addingTimeInterval(Double(index) * 3_000)
            let pool: RunnerPool = index % 3 == 0 ? .macOS : .linux
            let wait = Double((index * 37) % 900)
            let duration = Double(300 + (index * 53) % 1_500)
            jobs.append(JobRecord(
                repository: "example-org/app",
                jobID: index,
                runID: index / 2,
                runAttempt: 1,
                workflow: "CI",
                pool: pool,
                ranHere: index % 5 != 0,
                status: .completed,
                conclusion: index % 17 == 0 ? "cancelled" : (index % 11 == 0 ? "failure" : "success"),
                createdAt: created,
                startedAt: created.addingTimeInterval(wait),
                completedAt: created.addingTimeInterval(wait + duration),
                runnerName: "\(pool.rawValue)-runner \(index % 4 + 1)"
            ))
        }
        return jobs
    }

    private func snapshot(_ view: NSView, named name: String) throws {
        guard let directory = ProcessInfo.processInfo.environment["TARTELET_HISTORY_SNAPSHOT_DIR"] else {
            return
        }
        let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        try png.write(to: URL(fileURLWithPath: directory).appending(component: "history-\(name).png"))
    }
}
