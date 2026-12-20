@testable import ControlDomain
import Foundation
import XCTest

/// A child that keeps writing is stopped at the output cap, and the pipes stay drained.
final class BoundedProcessTests: XCTestCase {
    func testCapturedOutputStopsAtTheByteCap() async {
        let outcome = await BoundedProcess.run(
            "/usr/bin/yes", [], deadline: 2, outputLimit: 1_024
        )
        XCTAssertTrue(outcome.truncated, "yes writes past the cap")
        XCTAssertLessThanOrEqual(outcome.stdout.count, 1_024)
        XCTAssertTrue(outcome.timedOut || outcome.exit != 0)
    }
}
