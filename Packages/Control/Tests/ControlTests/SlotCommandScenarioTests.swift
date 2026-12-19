import ControlProtocol
import Foundation
import VirtualMachineData
import VirtualMachineDomain
import XCTest

/// Every `slots` command and every refusal, through the real command and the real server on a temporary socket.
@MainActor
final class SlotCommandScenarioTests: XCTestCase {
    private var rig: SlotRig?

    override func tearDown() async throws {
        rig?.stopServer()
        rig = nil
        try await super.tearDown()
    }

    private func started() async throws -> SlotRig {
        let rig = try await SlotRig()
        rig.startServer()
        self.rig = rig
        return rig
    }

    func testSchemaListsEverySlotsCommandWithItsResultAndErrorCodes() async throws {
        let rig = try await started()
        let schema = try await rig.run("schema")
        let commands = try XCTUnwrap(schema.result["commands"] as? [[String: Any]])
        let slots = commands.filter { ($0["words"] as? [String])?.first == "slots" }
        XCTAssertEqual(Set(slots.compactMap { ($0["words"] as? [String])?.joined(separator: " ") }), [
            "slots", "slots roles", "slots role add", "slots role remove", "slots role restart", "slots set", "slots switch", "slots drain", "slots use",
            "slots cancel", "slots preset list", "slots preset save", "slots preset remove"
        ])
        for command in slots {
            let name = (command["words"] as? [String])?.joined(separator: " ") ?? ""
            XCTAssertNotNil(command["result"] as? String, name)
            XCTAssertFalse((command["errors"] as? [[String: Any]] ?? []).isEmpty, name)
            let flags = (command["flags"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }
            let takesDryRun = flags.contains("--dry-run")
            XCTAssertEqual(takesDryRun, command["writes"] as? Bool, "every write, and only a write, takes --dry-run: \(name)")
        }
        let setFlags = slots.first { $0["words"] as? [String] == ["slots", "set"] }?["flags"] as? [[String: Any]]
        let vm = try XCTUnwrap(setFlags?.first { $0["name"] as? String == "--vm" })
        XCTAssertEqual(vm["kind"] as? String, "string")
        XCTAssertEqual(vm["repeatable"] as? Bool, true)
        XCTAssertTrue((schema.result["exits"] as? [[String: Any]] ?? []).contains { $0["code"] as? Int == 3 })

        let listed = Set(ControlCommands.SlotErrors.all.map(\.code))
        let raised = Set(SlotError.Code.allCases.map(\.rawValue) + SlotBlock.Code.allCases.map(\.rawValue))
        XCTAssertEqual(listed, raised.union(["stillPending", "replaced"]), "the schema lists exactly the codes the app and the command raise")
        XCTAssertTrue(listed.allSatisfy { !$0.contains("-") && $0.first?.isLowercase == true }, "codes are camelCase like the others")
    }

    func testReadsBeforeAnythingIsSet() async throws {
        let rig = try await started()
        let status = try await rig.run("slots")
        XCTAssertEqual(status.exit, 0)
        XCTAssertEqual(status.state, "settled")
        XCTAssertNil(status.result["plan"])
        XCTAssertEqual(status.result["seats"] as? [String: Int], ["macOS": 2])
        XCTAssertEqual((status.result["actual"] as? [String: Any])?["poolReport"] as? String, "missing")
        let reply1 = try await rig.run("slots", "roles")
        XCTAssertEqual(reply1.result["roles"] as? [String], [])
        let reply2 = try await rig.run("slots", "preset", "list")
        XCTAssertEqual(reply2.result["presets"] as? [String], [])
        XCTAssertNil(rig.file(FileSlotStore.planFile), "a read writes nothing")
    }

    func testRoleAddTakesOnlyMacOSVMsTarteletStartsAndStops() async throws {
        let rig = try await started()
        let refusals: [Refusal] = [
            Refusal(["linux-1"], 1, "notMacOS"),
            Refusal(["lab-2"], 1, "notManaged"),
            Refusal(["qa-1"], 1, "notMacOS"),
            Refusal(["nope"], 2, "notFound"),
            Refusal(["pool"], 2, "reservedName")
        ]
        for refusal in refusals {
            let reply = try await rig.run(["slots", "role", "add"] + refusal.argv)
            XCTAssertEqual(reply.exit, refusal.exit, refusal.name)
            XCTAssertEqual(reply.code, refusal.code, refusal.name)
        }
        let reply3 = try await rig.run("slots", "role", "add", "qa-1", "--macos")
        XCTAssertEqual(reply3.exit, 0)
        let roles = try await rig.run("slots", "role", "add", "ci-mac").result["roles"] as? [[String: Any]]
        XCTAssertEqual(roles?.map { $0["name"] as? String }, ["qa-1", "ci-mac"])
        XCTAssertEqual(roles?.map { $0["source"] as? String }, ["launcher", "tart"])
        XCTAssertEqual(roles?.last?["os"] as? String, "macOS")
        XCTAssertEqual(rig.world.host.shutdownRequests, [], "tagging stops nothing")

        rig.world.launcher.add(.example("lab-2"))
        try await rig.world.manualMachines.addLauncher(.example("lab-2"))
        let list = try await rig.run("vm", "list")
        let rows = (list.result["machines"] as? [[String: Any]])?.filter { $0["name"] as? String == "lab-2" }
        XCTAssertEqual(rows?.count, 1, "the Tart guest a launcher VM runs is its row, not a second one")
        XCTAssertEqual(rows?.first?["ownership"] as? String, "launcher")
        let hiddenRows = list.result["hiddenByLauncher"] as? [[String: Any]]
        XCTAssertEqual(hiddenRows?.map { $0["name"] as? String }, ["lab-2"], "vm list names the machine it left off")
        XCTAssertEqual(hiddenRows?.first?["launcher"] as? String, "lab-2")
        XCTAssertEqual(hiddenRows?.first?["library"] as? String, SlotRig.lab)
        XCTAssertTrue((hiddenRows?.first?["note"] as? String)?.contains("launcher VM lab-2") == true)
        let before = try await rig.run("slots")
        let beforeNotes = before.result["notes"] as? [String]
        XCTAssertTrue(beforeNotes?.contains { $0.contains("lab-2") && $0.contains("launcher VM lab-2") } == true, "slots names it too: \(beforeNotes ?? [])")
        let start = try await rig.run("vm", "start", "lab-2")
        XCTAssertEqual(start.exit, 0, "the name is no longer ambiguous: \(start.json)")
        XCTAssertEqual(start.result["state"] as? String, "running")
        let twice = try await rig.run("slots", "role", "add", "lab-2", "--macos")
        XCTAssertEqual(twice.exit, 0)
        let labs = (twice.result["roles"] as? [[String: Any]])?.filter { $0["name"] as? String == "lab-2" }
        XCTAssertEqual(labs?.count, 1, "one role for the VM")
        XCTAssertEqual(labs?.first?["source"] as? String, "launcher")
        let status = try await rig.run("slots")
        let notes = status.result["notes"] as? [String]
        XCTAssertFalse(notes?.contains { $0.contains("lab-2") } == true, "once the launcher runs its own guest the note is gone: \(notes ?? [])")
        let vms = (status.result["actual"] as? [String: Any])?["vms"] as? [[String: Any]]
        XCTAssertEqual(vms?.filter { $0["name"] as? String == "lab-2" }.count, 1)

        rig.world.manualMachines.remove(ManualMachineID(library: rig.world.selectedLibrary, name: "ci-mac"))
        rig.world.launcher.add(.example("ci-mac"))
        try await rig.world.manualMachines.addLauncher(.example("ci-mac"))
        let clash = try await rig.run("slots", "role", "add", "ci-mac", "--macos")
        XCTAssertEqual(clash.code, "ambiguous", "a role is known by its name, so a second VM of that name cannot be one")
        XCTAssertEqual(rig.world.host.launched, [], "tagging starts nothing")
    }

    private func runQAGuestAsTartMachine(_ rig: SlotRig) {
        rig.world.host.libraries[SlotRig.lab, default: [:]]["qa-1"] = .running
        rig.world.host.running.append(ManualMachineID(library: SlotRig.lab, name: "qa-1"))
    }

    func testTheNoteAboutAHiddenMachineAppearsOnlyWhenTheLaunchersClaimIsInDoubt() async throws {
        let rig = try await started()
        runQAGuestAsTartMachine(rig)
        rig.qa.status = "running (pid 1)"
        let normal = try await rig.run("vm", "list")
        let qaRows = (normal.result["machines"] as? [[String: Any]])?.filter { $0["name"] as? String == "qa-1" }
        XCTAssertEqual(qaRows?.count, 1, "the launcher running its own guest is one row")
        XCTAssertEqual((normal.result["hiddenByLauncher"] as? [[String: Any]])?.count, 0, "and says nothing: \(normal.result["hiddenByLauncher"] ?? "")")
        let normalSlots = try await rig.run("slots")
        XCTAssertFalse((normalSlots.result["notes"] as? [String])?.contains { $0.contains("qa-1") } == true)

        rig.qa.status = "stopped"
        let doubt = try await rig.run("vm", "list")
        let hidden = doubt.result["hiddenByLauncher"] as? [[String: Any]]
        XCTAssertEqual(hidden?.map { $0["name"] as? String }, ["qa-1"], "the machine runs while its launcher reports stopped")
        XCTAssertEqual(hidden?.first?["launcher"] as? String, "qa-1")
        XCTAssertTrue((hidden?.first?["note"] as? String)?.contains("reports stopped") == true)
        let doubtSlots = try await rig.run("slots")
        XCTAssertTrue((doubtSlots.result["notes"] as? [String])?.contains { $0.contains("qa-1") && $0.contains("reports stopped") } == true)
    }

    func testTheVMListShapeInTheSchemaNamesEveryKeyOfTheReply() async throws {
        let rig = try await started()
        runQAGuestAsTartMachine(rig)
        rig.world.host.otherGuests = [RunningGuest(vmDirectory: "process 1", spec: GuestSpec(os: .other, cpuCount: 2, memoryBytes: 4 << 30), displayName: "Desk")]
        let schema = try await rig.run("schema")
        let commands = try XCTUnwrap(schema.result["commands"] as? [[String: Any]])
        let shape = try XCTUnwrap(commands.first { $0["words"] as? [String] == ["vm", "list"] }?["result"] as? String)
        let words = Set(shape.split { !$0.isLetter && !$0.isNumber }.map(String.init))
        let reply = try await rig.run("vm", "list")
        func check(_ keys: some Sequence<String>, _ what: String) {
            for key in keys {
                XCTAssertTrue(words.contains(key), "\(what) has \(key), which the schema's shape does not name")
            }
        }
        check(reply.result.keys, "vm list's result")
        let machines = try XCTUnwrap(reply.result["machines"] as? [[String: Any]])
        check(Set(machines.flatMap(\.keys)), "a machine")
        check(Set(machines.compactMap { $0["spec"] as? [String: Any] }.flatMap(\.keys)), "a machine's spec")
        check(Set(machines.compactMap { $0["unavailable"] as? [String: Any] }.flatMap(\.keys)), "a machine's unavailable")
        check(Set(machines.compactMap { $0["available"] as? [String] }.flatMap { $0 }), "a machine's available")
        let guests = try XCTUnwrap(reply.result["otherGuests"] as? [[String: Any]])
        XCTAssertFalse(guests.isEmpty, "this reply must carry another guest for the check to mean anything")
        check(Set(guests.flatMap(\.keys)), "another guest")
        let hidden = try XCTUnwrap(reply.result["hiddenByLauncher"] as? [[String: Any]])
        XCTAssertFalse(hidden.isEmpty, "this reply must carry a hidden machine for the check to mean anything")
        check(Set(hidden.flatMap(\.keys)), "a hidden machine")
    }

    func testRoleAddReportsTheVMsRealStateInTheReplyAndTheDryRun() async throws {
        let rig = try await started()
        func state(_ reply: SlotRig.Reply) -> String? {
            (reply.result["roles"] as? [[String: Any]])?.first { $0["name"] as? String == "qa-1" }?["state"] as? String
        }
        let stoppedDry = try await rig.run("slots", "role", "add", "qa-1", "--macos", "--dry-run")
        XCTAssertEqual(state(stoppedDry), "stopped")
        rig.qa.status = "running (pid 1)"
        let runningDry = try await rig.run("slots", "role", "add", "qa-1", "--macos", "--dry-run")
        XCTAssertEqual(state(runningDry), "running", "a dry run shows the VM as it runs, not unavailable")
        let afterDryRuns = try await rig.run("slots", "roles")
        XCTAssertEqual((afterDryRuns.result["roles"] as? [[String: Any]])?.count, 0, "neither dry run saved the role")
        let added = try await rig.run("slots", "role", "add", "qa-1", "--macos")
        XCTAssertEqual(state(added), "running")
        let listed = try await rig.run("slots", "roles")
        XCTAssertEqual(state(listed), "running", "and a later read agrees")
    }

    func testSetChecksTheSplitBeforeItSavesAnything() async throws {
        let rig = try await started()
        let reply4 = try await rig.run("slots", "role", "add", "qa-1", "--macos")
        XCTAssertEqual(reply4.exit, 0)
        let refusals: [Refusal] = [
            Refusal(["--pool", "2", "--vm", "qa-1"], 1, "invalidSplit"),
            Refusal(["--pool", "0", "--vm", "qa-1", "--vm", "qa-1"], 1, "invalidSplit"),
            Refusal(["--pool", "1", "--vm", "ghost"], 2, "notFound"),
            Refusal(["--vm", "qa-1"], 2, "usage"),
            Refusal(["--pool", "-1"], 2, "usage"),
            Refusal(["--pool", "1", "--vm"], 2, "usage")
        ]
        for refusal in refusals {
            let reply = try await rig.run(["slots", "set"] + refusal.argv)
            XCTAssertEqual(reply.exit, refusal.exit, refusal.name)
            XCTAssertEqual(reply.code, refusal.code, refusal.name)
        }
        XCTAssertNil(rig.file(FileSlotStore.planFile), "no refused write saves a plan")

        rig.world.ownPoolSeats = 1
        let own = try await rig.run("slots", "set", "--pool", "1", "--vm", "qa-1")
        XCTAssertEqual(own.code, "invalidSplit")
        XCTAssertTrue(own.message.contains("own macOS runner pool holds 1"), own.message)
        rig.world.ownPoolSeats = 0

        let set = try await rig.run("slots", "set", "--pool", "1", "--vm", "qa-1")
        XCTAssertEqual(set.exit, 0)
        XCTAssertEqual(set.generation, 1)
        XCTAssertEqual(set.state, "blocked", "no pool has reported yet")
        XCTAssertEqual((set.result["blocked"] as? [[String: Any]])?.first?["code"] as? String, "poolNotReporting")
        XCTAssertNotNil(rig.file(FileSlotStore.planFile))
    }

    func testEveryDryRunLeavesTheSlotFilesUnchanged() async throws {
        let rig = try await started()
        try await rig.standardSetup()
        let before = [FileSlotStore.planFile, FileSlotStore.configFile].map(rig.file)
        let writes: [[String]] = [
            ["role", "add", "linux-1"], ["role", "remove", "ci-mac"], ["set", "--pool", "1", "--vm", "qa-1"], ["switch", "pool", "qa-1"],
            ["drain"], ["use", "runner-plus-qa"], ["cancel"], ["preset", "save", "solo", "--pool", "1"], ["preset", "remove", "two-runners"]
        ]
        for write in writes {
            let reply = try await rig.run(["slots"] + write + ["--dry-run"])
            let name = write.joined(separator: " ")
            if write == ["role", "add", "linux-1"] {
                XCTAssertEqual(reply.code, "notMacOS", "a dry run refuses as the write would")
                continue
            }
            XCTAssertEqual(reply.exit, 0, name)
            if write != ["cancel"] {
                XCTAssertEqual(reply.result["dryRun"] as? Bool, true, name)
            }
        }
        let dry = try await rig.run("slots", "switch", "pool", "qa-1", "--dry-run")
        XCTAssertEqual(dry.generation, 2, "a dry run shows the generation it would write")
        XCTAssertEqual((dry.result["steps"] as? [[String: Any]])?.compactMap { $0["action"] as? String }, ["waitPool", "start"])
        XCTAssertEqual([FileSlotStore.planFile, FileSlotStore.configFile].map(rig.file), before, "no dry run wrote a file")
        let reply5 = try await rig.run("slots")
        XCTAssertEqual(reply5.generation, 1)
    }

    func testSwitchDrainUseAndPresetsRefuseWhatTheyCannotDo() async throws {
        let rig = try await started()
        let reply6 = try await rig.run("slots", "switch", "pool", "off")
        XCTAssertEqual(reply6.code, "noPlan")
        try await rig.standardSetup()
        let refusals: [Refusal] = [
            Refusal(["switch", "qa-1", "pool"], 1, "notInPlan"),
            Refusal(["switch", "off", "pool"], 1, "invalidSplit"),
            Refusal(["switch", "pool", "pool"], 2, "usage"),
            Refusal(["switch", "pool", "ghost"], 2, "notFound"),
            Refusal(["drain", "--seats", "3"], 1, "invalidSplit"),
            Refusal(["use", "ghost"], 2, "notFound"),
            Refusal(["preset", "save", "bad name"], 2, "invalidName"),
            Refusal(["preset", "save", "big", "--pool", "2", "--vm", "qa-1"], 1, "invalidSplit"),
            Refusal(["preset", "remove", "ghost"], 2, "notFound"),
            Refusal(["role", "remove", "ghost"], 2, "notFound"),
            Refusal(["bogus"], 2, "usage")
        ]
        for refusal in refusals {
            let reply = try await rig.run(["slots"] + refusal.argv)
            XCTAssertEqual(reply.exit, refusal.exit, refusal.name)
            XCTAssertEqual(reply.code, refusal.code, refusal.name)
        }
        let reply7 = try await rig.run("slots", "switch", "pool", "qa-1")
        XCTAssertEqual(reply7.generation, 2)
        let reply8 = try await rig.run("slots", "role", "remove", "qa-1")
        XCTAssertEqual(reply8.code, "roleInUse")
        let reply9 = try await rig.run("slots", "switch", "qa-1", "ci-mac")
        XCTAssertEqual(reply9.plan?["vms"] as? [String], ["ci-mac"])
        let presets = try await rig.run("slots", "preset", "list").result["presets"] as? [[String: Any]]
        XCTAssertEqual(presets?.map { $0["name"] as? String }, ["two-runners", "runner-plus-qa"])
        XCTAssertEqual(presets?.map { $0["active"] as? Bool }, [false, false])
        let reply10 = try await rig.run("slots", "drain")
        XCTAssertEqual(reply10.plan?["pool"] as? Int, 0)
        let reply11 = try await rig.run("slots", "preset", "save", "now")
        XCTAssertEqual(reply11.exit, 0, "with no flags it saves the current plan")
        let saved = try await rig.run("slots", "preset", "list").result["presets"] as? [[String: Any]]
        XCTAssertEqual(saved?.last?["vms"] as? [String], ["ci-mac"])
        XCTAssertEqual(saved?.last?["active"] as? Bool, true)
        let reply12 = try await rig.run("slots", "preset", "remove", "now")
        XCTAssertEqual(reply12.exit, 0)
    }

    func testWithTheAppClosedASlotsCommandExits69() async throws {
        let rig = try await SlotRig()
        for argv in [["slots"], ["slots", "use", "two-runners", "--wait", "5"]] {
            let reply = try await rig.run(argv)
            XCTAssertEqual(reply.exit, 69, argv.joined(separator: " "))
            XCTAssertEqual(reply.code, "not-running")
        }
        let reply13 = try await rig.run("slots", "use", "x", "--wait", "soon")
        XCTAssertEqual(reply13.exit, 2, "a bad --wait is a usage error, even with the app closed")
        let twice = try await rig.run("slots", "use", "x", "--wait", "1", "--wait", "2")
        XCTAssertEqual(twice.exit, 2, "a second --wait is not sent to the app")
    }
}

/// A command that must be refused, with the exit and code it must end with.
private struct Refusal {
    var argv: [String]
    var exit: Int32
    var code: String

    init(_ argv: [String], _ exit: Int32, _ code: String) {
        self.argv = argv
        self.exit = exit
        self.code = code
    }

    var name: String {
        argv.joined(separator: " ")
    }
}
