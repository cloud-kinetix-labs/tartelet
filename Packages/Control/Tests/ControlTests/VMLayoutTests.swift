import ControlProtocol
import XCTest

/// The naming convention, the check of a Mac's VMs against it, and the dry-run plan to reach the minimal layout.
final class VMLayoutTests: XCTestCase {
    private func machine(_ name: String, _ guest: VMLayout.Guest, _ use: VMLayout.Use) -> VMLayout.Machine {
        VMLayout.Machine(name: name, guest: guest, use: use)
    }

    /// A Mac as it looks before the convention: pool templates, a runner clone, a role, a manual VM, a launcher VM.
    private var oldLayout: [VMLayout.Machine] {
        [
            machine("mac-template", .darwin, .poolTemplate),
            machine("linux-template", .linux, .poolTemplate),
            machine("mac-template-1", .darwin, .runnerClone),
            machine("ci-mac", .darwin, .slotsRole),
            machine("linux-1", .linux, .manualVM),
            machine("base", .darwin, .unused),
            machine("qa-1", .other, .slotsRole),
            machine("lab-2", .darwin, .manualVM)
        ]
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
        for name in ["ci-mac", "mac-template", "Dev-mac-01", "dev-win-01", "dev-mac-1", "dev-mac-01-", "qa-1", "dev-mac-01-x", ""] {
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
        XCTAssertEqual(suggestions["base"], "dev-mac-01", "a machine with no other sign is a dev VM")
        XCTAssertEqual(suggestions["lab-2"], "dev-mac-02", "numbers run on from the names already suggested")
        XCTAssertEqual(suggestions["linux-1"], "dev-lnx-01")
        XCTAssertNil(suggestions["qa-1"], "a launcher VM has no known system, so no name is invented")
    }

    func testTheSameNameInTwoLibrariesIsJudgedOnce() {
        let layout = [machine("lab-2", .darwin, .manualVM), machine("lab-2", .darwin, .unused), machine("dev-mac-01", .darwin, .manualVM)]
        XCTAssertEqual(VMLayout.check(layout).nonConforming.map(\.name), ["lab-2"])
        XCTAssertEqual(VMLayout.plan(layout).renames.map(\.from), ["lab-2"])
    }

    func testCheckNumbersRunPastNamesAlreadyOnTheMac() {
        let layout = [machine("dev-mac-01", .darwin, .manualVM), machine("scratch", .darwin, .unused)]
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

    func testPlanRenamesEachSuggestionAndNamesWhatReferencesTheOldName() throws {
        let plan = VMLayout.plan(oldLayout)
        XCTAssertTrue(plan.dryRun)
        XCTAssertFalse(plan.nothingToDo)
        let byFrom = Dictionary(uniqueKeysWithValues: plan.renames.map { ($0.from, $0) })
        XCTAssertEqual(byFrom["mac-template"]?.to, "ci-mac-02")
        XCTAssertTrue(try XCTUnwrap(byFrom["mac-template"]?.references).contains("pool"), "a pool setting names a template")
        XCTAssertTrue(try XCTUnwrap(byFrom["ci-mac"]?.references).contains("slots"), "the slots plan names a role")
        XCTAssertNil(byFrom["base"]?.references)
        XCTAssertNil(byFrom["qa-1"], "no system is known, so no rename is invented")
        XCTAssertTrue(plan.create.isEmpty, "the renames already give the Mac a dev VM and a ci template")
    }

    func testPlanAddsEachMissingRoleAsANewVMOnAnEmptyMac() {
        let plan = VMLayout.plan([])
        XCTAssertFalse(plan.nothingToDo)
        XCTAssertTrue(plan.renames.isEmpty)
        XCTAssertEqual(plan.create.map(\.name), ["dev-mac-01", "ci-mac-01"])
        XCTAssertEqual(plan.create.map(\.role), ["dev", "ci"])
        XCTAssertEqual(plan.create.map(\.system), ["mac", "mac"])
        XCTAssertEqual(plan.macOS.seats, 2)
        XCTAssertFalse(plan.macOS.overLimit)
    }

    func testPlanPutsANewVMOnLinuxWhenMacOSSeatsAreFull() {
        let layout = [machine("agt-mac-01", .darwin, .manualVM), machine("agt-mac-02", .darwin, .manualVM)]
        let plan = VMLayout.plan(layout)
        XCTAssertEqual(plan.create.map(\.name), ["dev-lnx-01", "ci-lnx-01"])
        XCTAssertEqual(plan.macOS.seats, 2)
    }

    func testPlanOfAMacThatFollowsTheConventionHasNothingToDo() {
        let layout = [machine("dev-mac-01", .darwin, .manualVM), machine("ci-mac-01", .darwin, .poolTemplate)]
        let plan = VMLayout.plan(layout)
        XCTAssertTrue(plan.nothingToDo)
        XCTAssertTrue(plan.renames.isEmpty)
        XCTAssertTrue(plan.create.isEmpty)
        XCTAssertTrue(plan.notes.isEmpty)
    }

    func testPlanSaysWhenTheMinimalLayoutWantsOneVMWhereTheMacHasSeveral() {
        let layout = [machine("dev-mac-01", .darwin, .manualVM), machine("dev-mac-02", .darwin, .manualVM), machine("ci-lnx-01", .linux, .poolTemplate)]
        let plan = VMLayout.plan(layout)
        XCTAssertFalse(plan.nothingToDo)
        XCTAssertTrue(plan.notes.contains { $0.contains("dev") && $0.contains("one") }, "\(plan.notes)")
    }

    func testPlanSaysWhenTheLayoutIsOverTheMacOSLimit() {
        let layout = [
            machine("dev-mac-01", .darwin, .manualVM),
            machine("agt-mac-01", .darwin, .manualVM),
            machine("ci-mac-01", .darwin, .poolTemplate)
        ]
        let plan = VMLayout.plan(layout)
        XCTAssertFalse(plan.nothingToDo)
        XCTAssertTrue(plan.macOS.overLimit)
        XCTAssertTrue(plan.notes.contains { $0.contains("macOS") }, "\(plan.notes)")
    }

    /// The example `docs/layout.md` shows for `layout check` and `layout plan --dry-run`.
    func testTheDocumentedExampleIsWhatTheCodeReports() {
        let layout = [machine("ci-mac", .darwin, .slotsRole), machine("qa-1", .other, .slotsRole)]
        let report = VMLayout.check(layout)
        XCTAssertEqual(report.nonConforming.map(\.name), ["ci-mac", "qa-1"])
        XCTAssertEqual(report.nonConforming.map(\.suggestion), ["ci-mac-01", nil])
        XCTAssertEqual(report.missing, ["dev", "ci"])
        XCTAssertEqual([report.macOS.seats, report.macOS.limit], [1, 2])
        XCTAssertFalse(report.macOS.overLimit)
        XCTAssertEqual(report.macOS.holders, ["ci-mac"])

        let plan = VMLayout.plan(layout)
        XCTAssertEqual(plan.renames.map(\.to), ["ci-mac-01"])
        XCTAssertEqual(plan.renames.first?.references, "The slots plan and role list name it; tag the renamed VM as a role and update the plan.")
        XCTAssertEqual(plan.create.map(\.name), ["dev-mac-01"])
        XCTAssertEqual(plan.create.map(\.role), ["dev"])
        XCTAssertEqual(plan.create.map(\.system), ["mac"])
        XCTAssertEqual([plan.macOS.seats, plan.macOS.limit], [2, 2])
        XCTAssertFalse(plan.macOS.overLimit)
        XCTAssertEqual(plan.macOS.holders, ["ci-mac-01", "dev-mac-01"])
        XCTAssertEqual(plan.notes, ["No system is known for qa-1, so no name is suggested; rename it by hand if it should follow the convention."])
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
