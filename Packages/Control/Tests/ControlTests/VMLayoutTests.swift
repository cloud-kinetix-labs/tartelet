import ControlProtocol
import XCTest

/// The naming convention, the check of a Mac's VMs against it, and the dry-run plan to reach the minimal layout.
final class VMLayoutTests: XCTestCase {
    private func machine(_ name: String, _ guest: VMLayout.Guest, _ use: VMLayout.Use) -> VMLayout.Machine {
        VMLayoutFixtures.machine(name, guest, use)
    }

    private var oldLayout: [VMLayout.Machine] {
        VMLayoutFixtures.oldLayout
    }

    func testParseAcceptsRoleOsAndTwoDigitNumber() {
        XCTAssertEqual(VMLayout.parse("dev-lnx-01"), VMLayout.Name(role: .dev, system: .lnx, number: 1, copy: nil))
        XCTAssertEqual(VMLayout.parse("ci-mac-01"), VMLayout.Name(role: .ci, system: .mac, number: 1, copy: nil))
        XCTAssertEqual(VMLayout.parse("agt-mac-12"), VMLayout.Name(role: .agt, system: .mac, number: 12, copy: nil))
    }

    func testParseReadsAPerJobCopySuffix() {
        XCTAssertEqual(VMLayout.parse("ci-mac-01-3"), VMLayout.Name(role: .ci, system: .mac, number: 1, copy: 3))
    }

    func testParseRejectsNamesOutsideTheConvention() {
        for name in ["ci-mac", "mac-template", "Dev-mac-01", "dev-win-01", "dev-mac-1", "dev-mac-00", "dev-mac-01-", "qa-1", "dev-mac-01-x", ""] {
            XCTAssertNil(VMLayout.parse(name), name)
        }
    }

    func testAConformingNameGetsNoHint() {
        XCTAssertNil(VMLayout.hint(for: "dev-mac-01", system: .mac, taken: []))
        XCTAssertNil(VMLayout.hint(for: "ci-lnx-02", system: nil, taken: []))
    }

    func testAHintNamesTheConventionAndASuggestionWhenTheSystemIsKnown() throws {
        let hint = try XCTUnwrap(VMLayout.hint(for: "qa-1", system: .lnx, taken: []))
        XCTAssertTrue(hint.contains("qa-1"), hint)
        XCTAssertTrue(hint.contains("<role>-<os>-<NN>"), hint)
        XCTAssertTrue(hint.contains("dev-lnx-01"), hint)
        XCTAssertTrue(hint.contains("tartelet help layout"), hint)
    }

    func testAHintSuggestsTheNextFreeNumberAndTakesTheRoleFromTheName() throws {
        let hint = try XCTUnwrap(VMLayout.hint(for: "ci-box", system: .mac, taken: ["ci-mac-01", "ci-mac-02"]))
        XCTAssertTrue(hint.contains("ci-mac-03"), hint)
    }

    func testAHintWithoutAKnownSystemStillShowsThePatternAndNoInventedName() throws {
        let hint = try XCTUnwrap(VMLayout.hint(for: "qa-1", system: nil, taken: []))
        XCTAssertTrue(hint.contains("<role>-<os>-<NN>"), hint)
        XCTAssertFalse(hint.contains("dev-mac-01"), hint)
        XCTAssertFalse(hint.contains("dev-lnx-01"), hint)
    }

    func testCheckListsEveryNameOutsideTheConventionExceptRunnerClones() {
        let report = VMLayout.check(oldLayout)
        XCTAssertEqual(report.convention, "<role>-<os>-<NN>")
        XCTAssertFalse(report.follows)
        XCTAssertTrue(report.conforming.isEmpty)
        XCTAssertEqual(
            report.nonConforming.map(\.name),
            ["base", "ci-mac", "lab-2", "linux-1", "linux-template", "mac-template", "qa-1"],
            "a runner clone is a per-job copy and is never judged"
        )
        let byName = Dictionary(uniqueKeysWithValues: report.nonConforming.map { ($0.name, $0) })
        XCTAssertEqual(byName["mac-template"]?.system, "darwin")
        XCTAssertEqual(byName["mac-template"]?.use, "poolTemplate")
    }

    func testCheckSuggestsAConformingNameFromTheRoleTheMachineHoldsAndItsSystem() {
        var suggestions: [String: String] = [:]
        for entry in VMLayout.check(oldLayout).nonConforming {
            suggestions[entry.name] = entry.suggestion
        }
        XCTAssertEqual(suggestions["ci-mac"], "ci-mac-01", "the name says ci")
        XCTAssertEqual(suggestions["mac-template"], "ci-mac-02", "a pool template is a ci template")
        XCTAssertEqual(suggestions["linux-template"], "ci-lnx-01")
        XCTAssertNil(suggestions["base"], "an image nothing uses and whose name says nothing has no role to suggest")
        XCTAssertEqual(suggestions["lab-2"], "dev-mac-01", "a VM in use with no other sign is a dev VM")
        XCTAssertEqual(suggestions["linux-1"], "dev-lnx-01")
        XCTAssertNil(suggestions["qa-1"], "a launcher VM has no known system, so no name is invented")
    }

    func testTheSameNameInTwoLibrariesIsJudgedOnce() {
        let layout = [machine("lab-2", .darwin, .manualVM), machine("lab-2", .darwin, .unused), machine("dev-mac-01", .darwin, .manualVM)]
        XCTAssertEqual(VMLayout.check(layout).nonConforming.map(\.name), ["lab-2"])
        XCTAssertEqual(VMLayout.plan(layout).renames.map(\.from), ["lab-2"])
    }

    func testCheckNumbersRunPastNamesAlreadyOnTheMac() {
        let layout = [machine("dev-mac-01", .darwin, .manualVM), machine("scratch", .darwin, .manualVM)]
        let report = VMLayout.check(layout)
        XCTAssertEqual(report.conforming, ["dev-mac-01"])
        XCTAssertEqual(report.nonConforming.first?.suggestion, "dev-mac-02")
    }

    func testCheckReportsTheRolesTheMacLacks() {
        XCTAssertEqual(VMLayout.check(oldLayout).missing, ["dev", "ci"])
        XCTAssertEqual(VMLayout.check([machine("dev-mac-01", .darwin, .manualVM)]).missing, ["ci"])
        XCTAssertEqual(VMLayout.check([machine("ci-lnx-01", .linux, .poolTemplate)]).missing, ["dev"])
        XCTAssertEqual(VMLayout.check([]).missing, ["dev", "ci"])
    }

    func testAPerJobCopyNameIsNotATemplate() {
        let layout = [machine("dev-mac-01", .darwin, .manualVM), machine("ci-mac-01-2", .darwin, .unused)]
        let report = VMLayout.check(layout)
        XCTAssertEqual(report.missing, ["ci"], "a copy needs its template")
        XCTAssertEqual(report.conforming, ["ci-mac-01-2", "dev-mac-01"])
    }

    func testAnAgtVMIsNeverMissing() {
        let layout = [machine("dev-mac-01", .darwin, .manualVM), machine("ci-mac-01", .darwin, .poolTemplate)]
        XCTAssertFalse(VMLayout.check(layout).missing.contains("agt"))
    }

    func testAMacThatFollowsTheConventionHasNoFinding() {
        let layout = [
            machine("dev-mac-01", .darwin, .manualVM),
            machine("ci-mac-01", .darwin, .poolTemplate),
            machine("ci-mac-01-1", .darwin, .runnerClone),
            machine("agt-lnx-01", .linux, .manualVM)
        ]
        let report = VMLayout.check(layout)
        XCTAssertTrue(report.follows)
        XCTAssertEqual(report.conforming, ["agt-lnx-01", "ci-mac-01", "dev-mac-01"])
        XCTAssertTrue(report.nonConforming.isEmpty)
        XCTAssertTrue(report.missing.isEmpty)
        XCTAssertEqual(report.macOS.seats, 2)
        XCTAssertEqual(report.macOS.limit, 2)
        XCTAssertFalse(report.macOS.overLimit, "one dev-mac plus one ci-mac copy fills a Mac")
    }

    func testLinuxGuestsTakeNoMacOSSeat() {
        let layout = [
            machine("dev-mac-01", .darwin, .manualVM),
            machine("ci-mac-01", .darwin, .poolTemplate),
            machine("dev-lnx-01", .linux, .manualVM),
            machine("ci-lnx-01", .linux, .poolTemplate),
            machine("agt-lnx-01", .linux, .manualVM)
        ]
        let seats = VMLayout.check(layout).macOS
        XCTAssertEqual(seats.holders, ["ci-mac-01", "dev-mac-01"])
        XCTAssertFalse(seats.overLimit)
    }

    func testAThirdMacOSVMOverTheLimitIsReportedWithoutFailingTheMac() {
        let layout = [
            machine("dev-mac-01", .darwin, .manualVM),
            machine("agt-mac-01", .darwin, .manualVM),
            machine("ci-mac-01", .darwin, .poolTemplate)
        ]
        let report = VMLayout.check(layout)
        XCTAssertEqual(report.macOS.seats, 3)
        XCTAssertTrue(report.macOS.overLimit)
        XCTAssertFalse(report.follows, "an over-limit layout is a finding even when every name follows the convention")
    }

    func testOldNamesStillCountTowardTheMacOSLimit() {
        let seats = VMLayout.check(oldLayout).macOS
        XCTAssertEqual(seats.holders, ["ci-mac", "lab-2", "mac-template"])
        XCTAssertTrue(seats.overLimit)
    }

    func testAnUnusedMacOSMachineHoldsNoSeatUnlessItsNameSaysItIsOne() {
        let layout = [machine("scratch", .darwin, .unused), machine("ci-mac-01", .darwin, .unused)]
        XCTAssertEqual(VMLayout.check(layout).macOS.holders, ["ci-mac-01"])
    }

    func testTheConventionNamesEveryRoleAndSystemAndTheLimit() {
        let convention = VMLayout.convention
        XCTAssertEqual(convention.name, "<role>-<os>-<NN>")
        XCTAssertEqual(convention.roles.map(\.role), ["dev", "ci", "agt"])
        XCTAssertEqual(convention.systems.map(\.code), ["mac", "lnx"])
        XCTAssertEqual(convention.macOSGuestLimit, 2)
        XCTAssertFalse(convention.minimalLayout.isEmpty)
    }

    func testTheHelpTextCarriesTheWholeConvention() {
        let text = VMLayout.helpText
        for needle in ["<role>-<os>-<NN>", "dev-lnx-01", "ci-mac-01", "dev", "ci", "agt", "git worktrees", "two", "layout check", "layout plan"] {
            XCTAssertTrue(text.contains(needle), "help layout no longer says \(needle)")
        }
    }

    func testTheMCPInstructionsAreAFewLinesThatCarryTheConvention() {
        let lines = VMLayout.mcpInstructions.split(separator: "\n")
        XCTAssertLessThanOrEqual(lines.count, 6)
        XCTAssertTrue(VMLayout.mcpInstructions.contains("<role>-<os>-<NN>"))
        XCTAssertTrue(VMLayout.mcpInstructions.contains("layout check"))
    }
}
