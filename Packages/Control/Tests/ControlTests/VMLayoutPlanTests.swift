import ControlProtocol
import XCTest

/// `layout plan`: the renames and new VMs that would reach the minimal layout, and what the plan must never do.
final class VMLayoutPlanTests: XCTestCase {
    private func machine(_ name: String, _ guest: VMLayout.Guest, _ use: VMLayout.Use) -> VMLayout.Machine {
        VMLayoutFixtures.machine(name, guest, use)
    }

    private var oldLayout: [VMLayout.Machine] {
        VMLayoutFixtures.oldLayout
    }

    func testPlanRenamesEachSuggestionAndNamesWhatReferencesTheOldName() throws {
        let plan = VMLayout.plan(oldLayout)
        XCTAssertTrue(plan.dryRun)
        XCTAssertFalse(plan.nothingToDo)
        let byMachine = Dictionary(uniqueKeysWithValues: plan.rows.map { ($0.machine, $0) })
        XCTAssertNil(byMachine["mac-template"], "a pool template keeps its name: a saved setting and its per-job copies carry it")
        XCTAssertEqual(byMachine["ci-mac"]?.row, "ci-mac-01")
        XCTAssertTrue(try XCTUnwrap(byMachine["ci-mac"]?.steps.first).contains("--guest-name ci-mac"), "the row points at the machine")
        XCTAssertNil(byMachine["qa-1"], "no system is known, so no row is invented")
        XCTAssertNil(byMachine["base"], "a base image is left alone")
        XCTAssertTrue(plan.create.isEmpty, "the renames already give the Mac a dev VM and a ci template")
    }

    func testPlanAddsEachMissingRoleAsANewVMOnAnEmptyMac() {
        let plan = VMLayout.plan([])
        XCTAssertFalse(plan.nothingToDo)
        XCTAssertTrue(plan.rows.isEmpty)
        XCTAssertEqual(plan.create.map(\.name), ["dev-mac-01", "ci-mac-01"])
        XCTAssertEqual(plan.create.map(\.role), ["dev", "ci"])
        XCTAssertEqual(plan.create.map(\.system), ["mac", "mac"])
        XCTAssertEqual(plan.macOS.seats, 2)
        XCTAssertFalse(plan.macOS.overLimit)
    }

    func testOfflineRemovalQuotesEachNameAsOneShellArgument() throws {
        for (name, argument) in [("dev-mac-01", "dev-mac-01"), ("", "''"), ("-dev", "'-dev'"), ("café", "'café'"), ("a'b", "'a'\\''b'")] {
            XCTAssertEqual(VMLayout.StaleReference(name: name, library: "/Volumes/Lab").fix, "tartelet vm remove \(argument)")
        }
        XCTAssertEqual(try ControlCommands.parse(["vm", "remove", "-dev"]).arguments, ["-dev"])
        XCTAssertThrowsError(try ControlCommands.parse(["vm", "remove", "--dev"]))
        XCTAssertFalse(VMLayout.StaleReference(name: "--dev", library: "/Volumes/Lab").fix.contains("vm remove"))
        XCTAssertFalse(VMLayout.StaleReference(name: "-h", library: "/Volumes/Lab").fix.contains("vm remove"))
    }

    func testUnavailableVMNamesStayReservedWithoutFillingRolesOrSeats() {
        let stale = [VMLayout.StaleReference(name: "dev-mac-01", library: "/Volumes/Lab")]
        let plan = VMLayout.plan([], staleReferences: stale)
        XCTAssertEqual(plan.create.map(\.name), ["dev-mac-02", "ci-mac-01"])
        XCTAssertEqual(plan.macOS.seats, 2)
        let report = VMLayout.check([machine("desk", .darwin, .manualVM)], staleReferences: stale)
        XCTAssertEqual(report.nonConforming.first?.suggestion, "dev-mac-02")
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
        XCTAssertTrue(plan.rows.isEmpty)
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

    func testAPlanNeverAddsMacOSSeatsBeyondTheVMsItCreates() {
        let playground = [
            machine("base", .darwin, .unused), machine("ci-mac", .darwin, .manualVM), machine("lab-2", .darwin, .manualVM),
            machine("linux-1", .linux, .manualVM), machine("qa-1", .other, .manualVM)
        ]
        for layout in [oldLayout, playground] {
            let seats = VMLayout.check(layout).macOS.seats
            let plan = VMLayout.plan(layout)
            let created = plan.create.filter { $0.system == "mac" }.count
            XCTAssertLessThanOrEqual(plan.macOS.seats, seats + created, "a plan that reaches the layout must not cost a seat: \(plan)")
        }
        XCTAssertFalse(VMLayout.plan(playground).macOS.overLimit, "two macOS seats in use stay two")
        XCTAssertTrue(VMLayout.plan(playground).rows.allSatisfy { $0.machine != "base" }, "the unused base image is left alone")
    }

    /// The example `docs/layout.md` shows for `layout check` and `layout plan --dry-run`.
    func testTheDocumentedExampleIsWhatTheCodeReports() {
        let layout = [machine("ci-mac", .darwin, .slotsRole), machine("qa-1", .other, .slotsRole)]
        let report = VMLayout.check(layout)
        XCTAssertEqual(report.nonConforming.map(\.name), ["ci-mac", "qa-1"])
        XCTAssertEqual(report.nonConforming.map(\.suggestion), ["ci-mac-01", nil])
        XCTAssertEqual(report.missing, ["dev"], "ci-mac is a ci template by its name")
        XCTAssertEqual([report.macOS.seats, report.macOS.limit], [1, 2])
        XCTAssertFalse(report.macOS.overLimit)
        XCTAssertEqual(report.macOS.holders, ["ci-mac"])

        let plan = VMLayout.plan(layout)
        XCTAssertEqual(plan.rows.map(\.row), ["ci-mac-01"])
        XCTAssertEqual(plan.rows.first?.steps, [
            "tartelet vm add ci-mac-01 --launcher --guest-name ci-mac --os macos --start <START> --stop <STOP> --status <STATUS>",
            "tartelet slots role remove ci-mac",
            "tartelet slots role add ci-mac-01"
        ])
        XCTAssertEqual(plan.create.map(\.name), ["dev-mac-01"])
        XCTAssertEqual(plan.create.map(\.role), ["dev"])
        XCTAssertEqual(plan.create.map(\.system), ["mac"])
        XCTAssertEqual([plan.macOS.seats, plan.macOS.limit], [2, 2])
        XCTAssertFalse(plan.macOS.overLimit)
        XCTAssertEqual(plan.macOS.holders, ["ci-mac-01", "dev-mac-01"], "the row stands in for the machine, which keeps its name")
        XCTAssertEqual(plan.notes, [
            "No name is suggested for qa-1: its system is not known, or nothing uses it and its name says nothing about a role. "
                + "Add a row with `--guest-name` for it (and `--os` for a launcher VM) if it should follow the convention.",
            "<START>, <STOP> and <STATUS> are the commands your VM tool provides to start, stop and read the status of that VM. "
                + "`tartelet vm launcher NAME` shows what a launcher VM already has saved."
        ])
    }
}
