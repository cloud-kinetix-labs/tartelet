import ControlProtocol
import XCTest

final class ControlFlagKindTests: XCTestCase {
    func testEachFlagKindParsesIntoItsOwnField() throws {
        let invocation = try ControlCommands.parse(["slots", "set", "--pool", "1", "--vm", "qa-1", "--vm", "qa-2", "--dry-run", "--wait", "5"])
        XCTAssertEqual(invocation.counts, ["--pool": 1, "--wait": 5])
        XCTAssertEqual(invocation.strings, ["--vm": ["qa-1", "qa-2"]])
        XCTAssertEqual(invocation.switches, ["--dry-run"])
    }

    func testCountFlagsKeepTheirOldRules() throws {
        XCTAssertEqual(try ControlCommands.parse(["capacity", "--macos", "1", "--macos", "2"]).counts, ["--macos": 2], "the last one counts")
        XCTAssertThrowsError(try ControlCommands.parse(["capacity", "--macos", "-1"]))
        XCTAssertThrowsError(try ControlCommands.parse(["capacity", "--macos"]))
    }

    func testAStringFlagNeedsAValueThatIsNotAnotherFlag() {
        XCTAssertThrowsError(try ControlCommands.parse(["slots", "set", "--vm", "--dry-run"])) { error in
            XCTAssertEqual((error as? ControlUsageError)?.message, "--vm needs a NAME")
        }
        XCTAssertThrowsError(try ControlCommands.parse(["slots", "--dry-run"]), "a read takes no --dry-run")
    }

    func testUsageShowsEachKind() {
        let set = ControlCommands.all.first { $0.words == ["slots", "set"] }
        XCTAssertEqual(set?.usage, "slots set [--pool N] [--vm NAME]... [--dry-run] [--wait S]")
        XCTAssertEqual(ControlCommands.all.first { $0.words == ["capacity"] }?.usage, "capacity [--macos N] [--linux N]")
    }
}
