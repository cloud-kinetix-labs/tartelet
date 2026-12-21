import ControlProtocol
import XCTest

/// The run and qa roles, rows that point at machines, images and guests Tartelet does not manage, and the host as a place.
final class VMLayoutRolesTests: XCTestCase {
    /// A Mac as a hands-on preview showed it: a golden image named by the wrong pool, a base image, a protected Linux template, a
    /// macOS pool template, two launcher VMs and a rehearsal's guest in its own Tart library.
    static var preview: [VMLayout.Machine] {
        [
            VMLayout.Machine(name: "golden-xcode-v1", guest: .darwin, use: .poolTemplate, pool: .linux),
            VMLayout.Machine(name: "base-xcode-r1", guest: .darwin, use: .unused),
            VMLayout.Machine(name: "box-linux-ci", guest: .linux, use: .manualVM, isProtected: true),
            VMLayout.Machine(name: "box-macos-ci", guest: .darwin, use: .poolTemplate, pool: .macOS),
            VMLayout.Machine(
                name: "svc1", guest: .other, use: .manualVM, isProtected: true, isRunning: true, isLauncher: true, guestName: "Svc"
            ),
            VMLayout.Machine(name: "desk2", guest: .other, use: .manualVM, isRunning: true, isLauncher: true),
            VMLayout.Machine(name: "scratch1", guest: .darwin, use: .manualVM, isRunning: true, isManaged: false)
        ]
    }

    private func suggestions(_ machines: [VMLayout.Machine]) -> [String: String] {
        var result: [String: String] = [:]
        for entry in VMLayout.check(machines).nonConforming {
            result[entry.name] = entry.suggestion
        }
        return result
    }

    func testRunAndQaAreNamesOfTheConvention() {
        XCTAssertEqual(VMLayout.parse("run-lnx-01")?.role, .run)
        XCTAssertEqual(VMLayout.parse("qa-mac-02")?.role, .qa)
        XCTAssertEqual(VMLayout.Role.allCases.map(\.rawValue), ["dev", "ci", "agt", "run", "qa"])
        XCTAssertNil(VMLayout.parse("stg-mac-01"), "there is no stg role")
        XCTAssertNil(VMLayout.parse("prd-mac-01"), "there is no prd role")
    }

    func testAMacWithNoRunOrQaVMIsMissingNeitherAndFollowsTheConvention() {
        let layout = [
            VMLayout.Machine(name: "dev-mac-01", guest: .darwin, use: .manualVM),
            VMLayout.Machine(name: "ci-mac-01", guest: .darwin, use: .poolTemplate)
        ]
        let report = VMLayout.check(layout)
        XCTAssertTrue(report.missing.isEmpty, "run and qa are there only when someone needs one")
        XCTAssertTrue(report.follows)
    }

    func testAProtectedVMWithNoSlotRoleIsARunVMAndNeverADevVM() {
        let found = suggestions(Self.preview)
        XCTAssertEqual(found["svc1"], "run-lnx-01")
        XCTAssertEqual(found["desk2"], "dev-lnx-02", "an unprotected Linux launcher is a dev VM, and keeps its own number")
        let plan = VMLayout.plan(Self.preview)
        XCTAssertEqual(plan.rows.first { $0.machine == "svc1" }?.role, "run")
        XCTAssertTrue(plan.create.isEmpty, "the launchers already give the Mac a dev VM and a ci template: \(plan.create)")
        let lab = [VMLayout.Machine(name: "lab", guest: .linux, use: .manualVM, isProtected: true)]
        XCTAssertEqual(suggestions(lab)["lab"], "run-lnx-01", "any protected VM nothing hands to a preset")
    }

    func testAProtectedVMThatHoldsASlotRoleIsNotARunVM() {
        let layout = [VMLayout.Machine(name: "lab", guest: .darwin, use: .slotsRole, isProtected: true)]
        XCTAssertEqual(suggestions(layout)["lab"], "dev-mac-01")
    }

    func testAMacOSLauncherVMThatHoldsASlotRoleIsAQAVMUnlessItsNameSaysDev() {
        let layout = [
            VMLayout.Machine(name: "lab1", guest: .darwin, use: .slotsRole, isLauncher: true),
            VMLayout.Machine(name: "lab2", guest: .darwin, use: .slotsRole, isLauncher: true),
            VMLayout.Machine(name: "my-dev-box", guest: .darwin, use: .slotsRole, isLauncher: true)
        ]
        let found = suggestions(layout)
        XCTAssertEqual(found["lab1"], "qa-mac-01")
        XCTAssertEqual(found["lab2"], "qa-mac-02")
        XCTAssertEqual(found["my-dev-box"], "dev-mac-01", "its name says it is the dev VM")
    }

    func testARunVMThatIsNotProtectedOrHoldsASlotRoleIsAProblemWithTheFix() {
        let layout = [
            VMLayout.Machine(name: "run-lnx-01", guest: .linux, use: .manualVM, isProtected: false),
            VMLayout.Machine(name: "run-lnx-02", guest: .linux, use: .slotsRole, isProtected: true),
            VMLayout.Machine(name: "run-lnx-03", guest: .linux, use: .manualVM, isProtected: true)
        ]
        let report = VMLayout.check(layout)
        XCTAssertEqual(report.problems.map(\.machine), ["run-lnx-01", "run-lnx-02"])
        XCTAssertEqual(report.problems.map(\.fix), ["tartelet vm protect run-lnx-01 on", "tartelet slots role remove run-lnx-02"])
        XCTAssertFalse(report.follows)
        XCTAssertEqual(VMLayout.plan(layout).problems, report.problems, "the plan carries the same problems")
    }

    func testAProtectedRunVMWithNoSlotRoleIsFine() {
        let report = VMLayout.check([VMLayout.Machine(name: "run-lnx-01", guest: .linux, use: .manualVM, isProtected: true)])
        XCTAssertTrue(report.problems.isEmpty)
    }

    func testAGoldenImageIsNeverOfferedARowAndAWrongSystemTemplateIsAProblem() throws {
        let report = VMLayout.check(Self.preview)
        let golden = try XCTUnwrap(report.places.first { $0.name == "golden-xcode-v1" })
        XCTAssertEqual(golden.status, "image", "it is the template of the linux pool but a macOS image")
        XCTAssertNil(golden.suggestion)
        XCTAssertNil(golden.role, "an image that templates are baked from is not a ci VM")
        XCTAssertEqual(report.places.first { $0.name == "base-xcode-r1" }?.status, "image")
        let problem = try XCTUnwrap(report.problems.first { $0.machine == "golden-xcode-v1" })
        XCTAssertTrue(problem.problem.contains("wrong system"), problem.problem)
        XCTAssertEqual(problem.fix, "tartelet settings set linux.template box-linux-ci", "the one Linux machine on the Mac")
        XCTAssertTrue(VMLayout.plan(Self.preview).rows.allSatisfy { $0.machine != "golden-xcode-v1" && $0.machine != "base-xcode-r1" })
    }

    func testAGuestInALibraryTartelettDoesNotManageIsCountedButNeverNamed() throws {
        let report = VMLayout.check(Self.preview)
        let scratch = try XCTUnwrap(report.places.first { $0.name == "scratch1" })
        XCTAssertEqual(scratch.status, "unmanaged")
        XCTAssertNil(scratch.suggestion)
        XCTAssertNil(scratch.role)
        XCTAssertTrue(report.macOS.holders.contains("scratch1"), "it runs, so it holds one of the two macOS seats")
        XCTAssertFalse(report.nonConforming.contains { $0.name == "scratch1" })
        let plan = VMLayout.plan(Self.preview)
        XCTAssertTrue(plan.rows.allSatisfy { $0.machine != "scratch1" })
        XCTAssertFalse(plan.create.contains { $0.role == "dev" }, "it is not the dev VM")
        XCTAssertTrue(plan.notes.contains { $0.contains("scratch1") && $0.contains("does not manage") }, "\(plan.notes)")
        var stopped = Self.preview
        stopped[6].isRunning = false
        XCTAssertFalse(VMLayout.check(stopped).macOS.holders.contains("scratch1"), "a stopped one holds no seat")
    }

    func testThePreviewMacSeatsTwoMacOSGuestsAndIsNotOverTheLimit() {
        let seats = VMLayout.check(Self.preview).macOS
        XCTAssertEqual(seats.holders, ["box-macos-ci", "scratch1"])
        XCTAssertFalse(seats.overLimit, "a golden image and a base image take no seat")
    }

    func testRowsPointAtTheMachineAndLeaveItsNameAlone() throws {
        let plan = VMLayout.plan(Self.preview)
        let run = try XCTUnwrap(plan.rows.first { $0.machine == "svc1" })
        XCTAssertEqual(run.row, "run-lnx-01")
        XCTAssertEqual(run.steps, [
            "tartelet vm add run-lnx-01 --launcher --guest-name Svc --start <START> --stop <STOP> --status <STATUS>",
            "tartelet vm protect svc1 off",
            "tartelet vm remove svc1",
            "tartelet vm protect run-lnx-01 on"
        ])
        let tart = try XCTUnwrap(plan.rows.first { $0.machine == "box-linux-ci" })
        XCTAssertEqual(tart.row, "ci-lnx-01")
        XCTAssertTrue(try XCTUnwrap(tart.steps.first).contains("--guest-name box-linux-ci"))
        XCTAssertFalse(plan.rows.contains { $0.machine == "box-macos-ci" }, "a pool template is named by a saved setting")
    }

    func testAQAVMHoldsASeatOnlyWhileItRuns() {
        var layout = [
            VMLayout.Machine(name: "qa-mac-01", guest: .darwin, use: .slotsRole),
            VMLayout.Machine(name: "qa-mac-02", guest: .darwin, use: .slotsRole),
            VMLayout.Machine(name: "dev-mac-01", guest: .darwin, use: .manualVM),
            VMLayout.Machine(name: "ci-mac-01", guest: .darwin, use: .poolTemplate)
        ]
        XCTAssertEqual(VMLayout.check(layout).macOS.holders, ["ci-mac-01", "dev-mac-01"])
        layout[0].isRunning = true
        XCTAssertEqual(VMLayout.check(layout).macOS.holders, ["ci-mac-01", "dev-mac-01", "qa-mac-01"])
        XCTAssertTrue(VMLayout.check(layout).macOS.overLimit)
    }

    func testEveryListingRowSaysWhereItRunsAndTheHostComesFirst() throws {
        let host = VMLayout.HostPlace(name: "this-mac", cpus: 16, memoryBytes: 128 << 30)
        let report = VMLayout.check(Self.preview, host: host)
        let first = try XCTUnwrap(report.places.first)
        XCTAssertEqual(first.where, "host")
        XCTAssertEqual(first.name, "this-mac")
        XCTAssertEqual(first.cpus, 16)
        XCTAssertEqual(report.places.filter { $0.where == "host" }.count, 1)
        XCTAssertTrue(report.places.dropFirst().allSatisfy { $0.where == "vm" })
        XCTAssertEqual(report.places.count, Self.preview.count + 1)
        XCTAssertEqual(VMLayout.plan(Self.preview, host: host).places, report.places)
        XCTAssertEqual(VMLayout.Listed.host(host).where, "host")
    }

    func testAHintKnowsTheRoleAndSlotRoleAddWarnsForARunVM() throws {
        let hint = try XCTUnwrap(VMLayout.hint(for: "lab1", system: .mac, taken: [], role: .qa))
        XCTAssertTrue(hint.contains("qa-mac-01"), hint)
        XCTAssertTrue(hint.contains("run or qa"), hint)
        let warning = try XCTUnwrap(VMLayout.slotRoleHint(for: "run-lnx-01", system: .mac, taken: []).first)
        XCTAssertTrue(warning.contains("run VM") && warning.contains("slots role remove run-lnx-01"), warning)
        XCTAssertEqual(
            VMLayout.slotRoleHint(for: "lab1", system: .mac, taken: []).first?.contains("qa-mac-01"), true,
            "a macOS slot role is a qa VM unless its name says dev"
        )
        XCTAssertTrue(VMLayout.slotRoleHint(for: "qa-mac-01", system: .mac, taken: []).isEmpty, "a conforming name needs no hint")
    }

    func testTheHelpTextAndMCPInstructionsNameRunQaAndTheHost() {
        for text in [VMLayout.helpText, VMLayout.mcpInstructions] {
            for needle in ["run", "qa", "host", "stg", "prd"] {
                XCTAssertTrue(text.contains(needle), "\(needle) is missing")
            }
        }
        XCTAssertEqual(VMLayout.convention.roles.map(\.role), ["dev", "ci", "agt", "run", "qa"])
        XCTAssertFalse(VMLayout.convention.host.isEmpty)
    }
}
