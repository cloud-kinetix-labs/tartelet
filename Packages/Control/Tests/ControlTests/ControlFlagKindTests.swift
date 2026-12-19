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

    func testACommandAfterTheDashesIsTakenVerbatimAndNeedsThem() throws {
        let invocation = try ControlCommands.parse([
            "vm", "exec", "qa-1", "--timeout", "9", "--user", "admin", "--host", "studio", "--", "git", "--help", "a b", "--timeout", "-x"
        ])
        XCTAssertEqual(invocation.arguments, ["qa-1"])
        XCTAssertEqual(invocation.counts, ["--timeout": 9])
        XCTAssertEqual(invocation.strings, ["--user": ["admin"], "--host": ["studio"]])
        XCTAssertEqual(invocation.rest, ["git", "--help", "a b", "--timeout", "-x"], "nothing after -- is read as a flag")

        XCTAssertThrowsError(try ControlCommands.parse(["vm", "exec"])) { error in
            XCTAssertEqual(
                (error as? ControlUsageError)?.message,
                "vm exec needs NAME. Usage: tartelet vm exec <NAME> [--timeout S] [--user USER] [--host NAME] -- <COMMAND>..."
            )
        }
        for argv in [["vm", "exec", "qa-1"], ["vm", "exec", "qa-1", "--"], ["vm", "exec", "qa-1", "--timeout", "5"]] {
            XCTAssertThrowsError(try ControlCommands.parse(argv), argv.joined(separator: " ")) { error in
                XCTAssertEqual(
                    (error as? ControlUsageError)?.message,
                    "vm exec needs `--` and a COMMAND after it. "
                        + "Usage: tartelet vm exec <NAME> [--timeout S] [--user USER] [--host NAME] -- <COMMAND>..."
                )
            }
        }
        XCTAssertThrowsError(try ControlCommands.parse(["vm", "exec", "qa-1", "--timeout", "0"])) { error in
            XCTAssertEqual((error as? ControlUsageError)?.message, "--timeout needs a whole number from 1 to 540")
        }
        XCTAssertThrowsError(try ControlCommands.parse(["vm", "exec", "qa-1", "--timeout", "541"])) { error in
            XCTAssertEqual((error as? ControlUsageError)?.message, "--timeout needs a whole number from 1 to 540")
        }
        XCTAssertNoThrow(try ControlCommands.parse(["vm", "exec", "qa-1", "--timeout", "540", "--", "true"]))
        XCTAssertThrowsError(try ControlCommands.parse(["vm", "stop", "qa-1", "--", "true"]), "only a command that takes them accepts --")
    }

    func testUsageShowsEachKind() {
        let set = ControlCommands.all.first { $0.words == ["slots", "set"] }
        XCTAssertEqual(set?.usage, "slots set [--pool N] [--vm NAME]... [--dry-run] [--wait S] [--if-generation N]")
        XCTAssertEqual(ControlCommands.all.first { $0.words == ["capacity"] }?.usage, "capacity [--macos N] [--linux N]")
        XCTAssertEqual(
            ControlCommands.all.first { $0.words == ["vm", "exec"] }?.usage,
            "vm exec <NAME> [--timeout S] [--user USER] [--host NAME] -- <COMMAND>..."
        )
    }
}
