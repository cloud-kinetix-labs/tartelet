import ControlProtocol
import Foundation
import XCTest

/// `docs/layout.md` states the defaults and the loop `layout size` uses.
final class VMSizingDocsTests: XCTestCase {
    private func section() throws -> String {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "docs/layout.md")
        let doc = try String(contentsOf: url, encoding: .utf8)
        let start = try XCTUnwrap(doc.range(of: "## Size a new Mac"), "docs/layout.md has no `Size a new Mac` section")
        return String(doc[start.lowerBound...])
    }

    func testTheDocListsEveryDefaultWithItsValueAndReason() throws {
        let text = try section()
        for name in VMSizing.defaultNames {
            let entry = VMSizing.defaultEntry(name)
            XCTAssertTrue(text.contains("`\(name)`"), "docs/layout.md no longer lists the default \(name)")
            if !entry.value.isEmpty {
                XCTAssertTrue(text.contains("| `\(name)` | \(entry.value) |"), "docs/layout.md states another value for \(name) than the code's: \(entry.value)")
            }
        }
    }

    func testTheDocWalksTheSizeValidateTuneLoopWithTheCommandsTheProposalNames() throws {
        let text = try section()
        for step in ["layout size", "analytics host", "analytics steps", "history import", "analytics diagnose", "allocation check", "analytics autotune"] {
            XCTAssertTrue(text.contains(step), "the loop in docs/layout.md no longer names \(step)")
        }
        for next in VMSizing.nextSteps {
            XCTAssertTrue(text.contains(next.command), "docs/layout.md does not show \(next.command)")
        }
    }

    func testTheDocStatesTheMinimumJobsAndTheGuardrailOnPressure() throws {
        let text = try section()
        XCTAssertTrue(text.contains("\(VMSizing.minimumJobs) finished jobs"), text)
        XCTAssertTrue(text.contains("warning"), "the doc says memory pressure never goes past warning")
        XCTAssertTrue(text.contains("--target-queue-p90"))
        XCTAssertTrue(text.contains("--dev-share"))
    }
}
