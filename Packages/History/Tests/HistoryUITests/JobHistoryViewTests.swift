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
    /// The settings window's content, and the capacity review sheet's content below its tab picker.
    private let sizes = [NSSize(width: 650, height: 400), NSSize(width: 600, height: 340)]

    func testEveryStateFitsTheSettingsWindowInLightAndDark() throws {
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

    func testFormatsMatchTheSampleNotation() {
        XCTAssertEqual(HistoryFormat.wait(274), "4m 34s")
        XCTAssertEqual(HistoryFormat.wait(1303), "21m 43s")
        XCTAssertEqual(HistoryFormat.wait(nil), "—")
        XCTAssertEqual(HistoryFormat.hours(21276), "5.91")
        XCTAssertEqual(HistoryFormat.span(3.9 * 3600), "3.9 hours")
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
        let start = now.addingTimeInterval(-14 * 86400)
        var ledger = JobHistoryLedger(host: "example-host", recordingSince: start)
        var jobs: [JobRecord] = []
        for index in 0 ..< 400 {
            let created = start.addingTimeInterval(Double(index) * 3000)
            let pool: RunnerPool = index % 3 == 0 ? .macOS : .linux
            let wait = Double((index * 37) % 900)
            let duration = Double(300 + (index * 53) % 1500)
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
        ledger.upsert(jobs)
        for pool in RunnerPool.allCases {
            ledger.record(LifecycleRecord(date: start, pool: pool, event: VirtualMachineLifecycleEvent(kind: .fleetStarted, slot: nil, template: "template")))
        }
        for job in jobs where job.ranHere {
            let slot = "guest-\(job.jobID)"
            for (kind, date) in [(VirtualMachineLifecycleEvent.Kind.started, job.createdAt), (.exited, job.completedAt ?? job.createdAt)] {
                ledger.record(LifecycleRecord(date: date, pool: job.pool ?? .linux, event: VirtualMachineLifecycleEvent(kind: kind, slot: slot, template: "template")))
            }
        }
        ledger.apply(JobImport(
            date: now,
            jobs: [],
            covered: ["example-org/app": DateInterval(start: start, end: now)],
            outcome: .complete
        ))
        return ledger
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
