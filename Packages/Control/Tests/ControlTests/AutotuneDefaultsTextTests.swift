import ControlProtocol
import Foundation
import SettingsDomain
import XCTest

/// The defaults and thresholds the help text and `docs/analytics.md` restate are the ones the code uses.
final class AutotuneDefaultsTextTests: XCTestCase {
    func testSettingsHelpStatesTheGuardrailDefaults() throws {
        let set = try XCTUnwrap(ControlCommands.all.first { $0.words == ["settings", "set"] }?.details)
        XCTAssertTrue(set.contains("(default \(AutotuneSettings.defaultCooldown) each)"), set)
        XCTAssertTrue(set.contains("takes 1-1000 (default \(AutotuneSettings.defaultRegressionPercent))"), set)
        XCTAssertTrue(set.contains("takes 0-100 (default \(AutotuneSettings.defaultMinimumConfidence))"), set)
    }

    func testRunHelpStatesTheThroughputDropRule() throws {
        let run = try XCTUnwrap(ControlCommands.all.first { $0.words == ["analytics", "autotune", "run"] }?.details)
        let minimum = ControlCommands.autotuneMinimumJobs
        XCTAssertTrue(
            run.contains("with \(minimum) or more jobs before, fewer than \(minimum) and fewer than a quarter as many"),
            run
        )
        XCTAssertEqual(ControlCommands.autotuneThroughputDropShare, 0.25, "the help text says a quarter")
    }

    func testAnalyticsDocStatesTheGuardrailDefaultsAndThresholds() throws {
        let doc = try String(contentsOf: Self.repository.appending(path: "docs/analytics.md"), encoding: .utf8)
        let minimum = ControlCommands.autotuneMinimumJobs
        for row in [
            "| `autotune.cooldown`, `autotune.holdout` | a duration from `1m` to `90d`, such as `30m`, `6h`, `2d` | "
                + "`\(AutotuneSettings.defaultCooldown)` |",
            "| `autotune.regressionPercent` | 1 to 1000 | \(AutotuneSettings.defaultRegressionPercent) |",
            "| `autotune.minimumConfidence` | 0 to 100, in percent | \(AutotuneSettings.defaultMinimumConfidence) |",
            "runs one pass every \(ControlCommands.autotuneTickSeconds / 60) minutes",
            "waits under \(ControlCommands.autotuneQueueFloorSeconds) s count as \(ControlCommands.autotuneQueueFloorSeconds) s",
            "rates under \(Int(ControlCommands.autotuneFailureFloor * 100))% count as",
            "at least \(ControlCommands.autotuneMinimumExtraFailures) more jobs failed",
            "\(minimum) or more jobs finished before the change, and fewer than \(minimum) and fewer than a quarter as many during",
            "Otherwise fewer than \(minimum) jobs on either side keeps the change"
        ] {
            XCTAssertTrue(doc.contains(row), "docs/analytics.md no longer says: \(row)")
        }
        XCTAssertEqual(AutotuneSettings.defaultHoldout, AutotuneSettings.defaultCooldown, "the doc and help give one default for both")
    }

    private static var repository: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
    }
}
