import ControlProtocol
import Foundation
import VirtualMachineDomain
import XCTest

/// `vm exec` end to end: every way into a guest and every refusal, through the real command and the real server, with
/// each defect set on the fakes before the command runs.
@MainActor
final class ExecCommandScenarioTests: XCTestCase {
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

    private func runs(_ name: String, in library: String? = nil) {
        guard let rig else {
            return XCTFail("no rig")
        }
        rig.world.host.libraries[library ?? rig.world.selectedLibrary, default: [:]][name] = .running
        let id = ManualMachineID(library: library ?? rig.world.selectedLibrary, name: name)
        rig.world.host.running.removeAll { $0 == id }
        rig.world.host.running.append(id)
    }

    /// A launcher VM that runs a Tart machine: its own guest when `guest` is nil, else the one it names.
    private func launcher(_ name: String, runs guest: String?, status: String = "running (pid 7)") async throws {
        guard let rig else {
            return XCTFail("no rig")
        }
        let machine = LauncherMachine.example(name, guestName: guest)
        rig.world.launcher.add(machine, status: status)
        try await rig.world.manualMachines.addLauncher(machine)
        let tart = guest ?? name
        rig.world.host.libraries[SlotRig.lab, default: [:]][tart] = status.hasPrefix("running") ? .running : .stopped
        rig.world.host.running.removeAll { $0.name == tart }
        if status.hasPrefix("running") {
            rig.world.host.running.append(ManualMachineID(library: SlotRig.lab, name: tart))
        }
    }

    func testSchemaListsVMExecWithItsShapeFlagsAndEveryCodeItCanEndWith() async throws {
        let rig = try await started()
        let schema = try await rig.run("schema")
        let commands = try XCTUnwrap(schema.result["commands"] as? [[String: Any]])
        let exec = try XCTUnwrap(commands.first { $0["words"] as? [String] == ["vm", "exec"] })
        XCTAssertEqual(exec["writes"] as? Bool, true, "a command in a guest changes what is there")
        XCTAssertEqual(exec["answeredLocally"] as? Bool, false)
        XCTAssertEqual(exec["arguments"] as? [String], ["NAME"])
        XCTAssertEqual(exec["rest"] as? String, "COMMAND")
        XCTAssertTrue(commands.allSatisfy { ($0["rest"] as? String) == nil || $0["words"] as? [String] == ["vm", "exec"] })
        XCTAssertEqual(
            (exec["flags"] as? [[String: Any]]).map { $0.map { "\($0["name"] ?? "") \($0["kind"] ?? "") \($0["value"] ?? "")" } },
            ["--timeout count S", "--user string USER", "--host string NAME"]
        )
        XCTAssertTrue((exec["result"] as? String)?.hasPrefix("{vm, exitCode, stdout, stderr") == true)
        let listed = Set(try XCTUnwrap(exec["errors"] as? [[String: Any]]).compactMap { $0["code"] as? String })
        let raised = Set(
            GuestCommandError.Code.allCases.map(\.rawValue)
                + ["stdinTooLarge", "stdinTimeout", "unknownHost", "hostsFile", "unreachableHost", "readOnly"]
        )
        XCTAssertEqual(listed, raised, "the schema lists exactly the codes the app and the command raise")
        XCTAssertTrue(listed.allSatisfy { !$0.contains("-") && $0.first?.isLowercase == true }, "codes are camelCase like the others")
        let exits = try XCTUnwrap(schema.result["exits"] as? [[String: Any]])
        XCTAssertEqual(exits.first { ($0["code"] as? Int) == 255 }?["meaning"] as? String, ControlExit.unreachableHost.meaning)
        for error in ControlCommands.ExecErrors.all {
            XCTAssertEqual(error.exit, ControlCommands.ExecErrors.exit(for: error.code).rawValue, error.code)
        }
        XCTAssertEqual(ControlCommands.ExecErrors.timedOut.exit, 75)
        XCTAssertEqual(ControlCommands.ExecErrors.unreachableHost.exit, 255)
    }

    func testACommandRunsInTheVMsOwnLibraryWhateverTheLibraryAndAsGiven() async throws {
        let rig = try await started()
        runs("ci-mac")
        let local = try await rig.run("vm", "exec", "ci-mac", "--", "/bin/echo", "a b", "--flag", "-n")
        XCTAssertEqual(local.exit, 0, local.json.description)
        XCTAssertEqual(local.json["ok"] as? Bool, true)
        XCTAssertEqual(local.result["vm"] as? String, "ci-mac")
        XCTAssertEqual(local.result["exitCode"] as? Int, 0)
        XCTAssertEqual(rig.world.host.execCommands.last?.id, ManualMachineID(library: rig.world.selectedLibrary, name: "ci-mac"))
        XCTAssertEqual(rig.world.host.execCommands.last?.command, GuestCommand(arguments: ["/bin/echo", "a b", "--flag", "-n"], timeout: .seconds(120)),
                       "the command is passed on as given, in no shell, with no user and the default wait")

        let other = try await rig.run("vm", "exec", "lab-2", "--", "uptime", "--timeout", "30")
        XCTAssertEqual(other.exit, 0, other.json.description)
        XCTAssertEqual(rig.world.host.execCommands.last?.id, ManualMachineID(library: SlotRig.lab, name: "lab-2"),
                       "another library's VM is found without naming the library")
        XCTAssertEqual(rig.world.host.execCommands.last?.command.arguments, ["uptime", "--timeout", "30"], "a flag after -- is the command's")

        let flagged = try await rig.run("vm", "exec", "ci-mac", "--timeout", "9", "--user", "admin", "--", "sh", "-c", "echo \"$HOME\"")
        XCTAssertEqual(flagged.exit, 0, flagged.json.description)
        XCTAssertEqual(
            rig.world.host.execCommands.last?.command,
            GuestCommand(arguments: ["sh", "-c", "echo \"$HOME\""], user: "admin", timeout: .seconds(9)),
            "the timeout and the user are passed on; no shell is added"
        )
    }

    func testALauncherVMsCommandRunsInTheTartMachineItRuns() async throws {
        let rig = try await started()
        try await launcher("studio", runs: nil)
        let own = try await rig.run("vm", "exec", "studio", "--", "uptime")
        XCTAssertEqual(own.exit, 0, own.json.description)
        XCTAssertEqual(rig.world.host.execCommands.last?.id, ManualMachineID(library: SlotRig.lab, name: "studio"))

        try await launcher("desk", runs: "desk-1")
        let named = try await rig.run("vm", "exec", "desk", "--", "uptime")
        XCTAssertEqual(named.exit, 0, named.json.description)
        XCTAssertEqual(rig.world.host.execCommands.last?.id, ManualMachineID(library: SlotRig.lab, name: "desk-1"), "the machine its guest name says")
        let byItsOwn = try await rig.run("vm", "exec", "desk-1", "--", "uptime")
        XCTAssertEqual(byItsOwn.exit, 2)
        XCTAssertEqual(byItsOwn.code, "notFound", "that Tart machine is the launcher's row, not a VM of its own")
        XCTAssertTrue(byItsOwn.message.contains("launcher VM desk"), byItsOwn.message)
        XCTAssertTrue(byItsOwn.message.contains("Run the command on desk"), byItsOwn.message)
    }

    func testALauncherVMsGuestThatWasSavedEarlierAndStoppedIsNamedWithItsLibrary() async throws {
        let rig = try await started()
        runs("desk-1", in: SlotRig.lab)
        _ = try await rig.run("vm", "list")
        try await launcher("desk", runs: "desk-1", status: "stopped")
        let reply = try await rig.run("vm", "exec", "desk", "--", "uptime")
        XCTAssertEqual(reply.exit, 1)
        XCTAssertEqual(reply.code, "notRunning")
        XCTAssertTrue(reply.message.contains("Tart machine desk-1 that desk runs is not running (Tart library \(SlotRig.lab))"), reply.message)
        XCTAssertEqual(rig.world.host.execCommands.count, 0, "nothing is asked of a guest that is not running")
    }

    func testTwoTartMachinesBehindOneLauncherVMAreRefusedAsAmbiguous() async throws {
        let rig = try await started()
        try await launcher("desk", runs: "desk-1")
        runs("desk-1", in: "/Volumes/Other/tart-home")
        let reply = try await rig.run("vm", "exec", "desk", "--", "uptime")
        XCTAssertEqual(reply.exit, 2)
        XCTAssertEqual(reply.code, "ambiguous", reply.json.description)
        XCTAssertEqual(rig.world.host.execCommands.count, 0)
    }

    func testTheReplyEndsWithTheCommandsOwnExitCodeAndBothOfItsOutputs() async throws {
        let rig = try await started()
        runs("ci-mac")
        rig.world.host.execResult = GuestCommandResult(exitCode: 7, stdout: "out", stderr: "err", stdoutTruncated: true)
        let reply = try await rig.run("vm", "exec", "ci-mac", "--", "false")
        XCTAssertEqual(reply.exit, 0, "a command that ran is no failure of vm exec, whatever it exited with")
        XCTAssertEqual(reply.result["exitCode"] as? Int, 7)
        XCTAssertEqual(reply.json["ok"] as? Bool, true)
        XCTAssertTrue(
            NSDictionary(dictionary: reply.result).isEqual(to: [
                "exitCode": 7, "stderr": "err", "stderrTruncated": false, "stdout": "out", "stdoutTruncated": true, "vm": "ci-mac"
            ]), reply.result.description
        )
        let schema = try await rig.run("schema")
        let commands = try XCTUnwrap(schema.result["commands"] as? [[String: Any]])
        let shape = try XCTUnwrap(commands.first { $0["words"] as? [String] == ["vm", "exec"] }?["result"] as? String)
        let named = Set(shape.split { !$0.isLetter && !$0.isNumber }.map(String.init))
        XCTAssertTrue(reply.result.keys.allSatisfy(named.contains), "the schema's shape names every key of the reply")
    }

    func testStandardInputReachesTheCommandAndIsNeverAnArgument() async throws {
        let rig = try await started()
        runs("ci-mac")
        let secret = Data("a secret\nsecond line".utf8)
        rig.input = { secret }
        rig.world.host.execEchoesInput = true
        let reply = try await rig.run("vm", "exec", "ci-mac", "--", "cat")
        XCTAssertEqual(reply.exit, 0, reply.json.description)
        XCTAssertEqual(reply.result["stdout"] as? String, "a secret\nsecond line")
        XCTAssertEqual(rig.world.host.execCommands.last?.command.standardInput, secret)
        XCTAssertFalse(rig.world.host.execCommands.last?.command.arguments.contains { $0.contains("secret") } ?? true)

        rig.input = { nil }
        _ = try await rig.run("vm", "exec", "ci-mac", "--", "cat")
        XCTAssertEqual(rig.world.host.execCommands.last?.command.standardInput, Data(), "no input, as for a terminal, is an empty one")
    }

    func testEveryRefusalNamesTheVMAndRunsNothing() async throws {
        let rig = try await started()
        struct Refusal {
            var argv: [String]
            var exit: Int32
            var code: String
            var said: String
        }
        func check(_ refusal: Refusal, line: UInt = #line) async throws {
            let before = rig.world.host.execCommands.count
            let reply = try await rig.run(refusal.argv)
            XCTAssertEqual(reply.exit, refusal.exit, refusal.argv.joined(separator: " "), line: line)
            XCTAssertEqual(reply.code, refusal.code, reply.json.description, line: line)
            XCTAssertTrue(reply.message.contains(refusal.said), "\(refusal.code) says: \(reply.message)", line: line)
            XCTAssertEqual(reply.json["ok"] as? Bool, false, line: line)
            XCTAssertEqual(rig.world.host.execCommands.count, before, "a refusal asks no guest: \(refusal.code)", line: line)
        }
        let selected = rig.world.selectedLibrary
        try await check(Refusal(argv: ["vm", "exec", "nobody", "--", "true"], exit: 2, code: "notFound", said: "No manual VM is named nobody"))
        try await check(Refusal(argv: ["vm", "exec", "ci-mac", "--", "true"], exit: 1, code: "notRunning", said: "ci-mac is stopped"))

        rig.world.launcher.add(.example("ci-mac"))
        try await rig.world.manualMachines.addLauncher(.example("ci-mac"))
        try await check(Refusal(argv: ["vm", "exec", "ci-mac", "--", "true"], exit: 2, code: "ambiguous", said: "More than one manual VM is named ci-mac"))
        rig.world.manualMachines.remove(ManualMachineID(launcher: "ci-mac"))

        rig.world.host.libraries[selected]?["ci-mac"] = .suspended
        try await check(Refusal(argv: ["vm", "exec", "ci-mac", "--", "true"], exit: 1, code: "notRunning", said: "ci-mac is suspended"))
        rig.world.host.libraries[selected]?["ci-mac"] = .running
        rig.world.host.omittedFromList = [ManualMachineID(library: selected, name: "ci-mac")]
        try await check(Refusal(argv: ["vm", "exec", "ci-mac", "--", "true"], exit: 1, code: "missing", said: "Tart no longer lists ci-mac"))
        rig.world.host.omittedFromList = []
        rig.world.host.libraries[selected] = nil
        try await check(
            Refusal(argv: ["vm", "exec", "ci-mac", "--", "true"], exit: 1, code: "libraryUnavailable", said: "The Tart library of ci-mac is not available")
        )
    }

    func testALauncherVMWithoutATartMachineHasNoWayInAndOneThatIsOffIsSaidToBeOff() async throws {
        let rig = try await started()
        let off = try await rig.run("vm", "exec", "qa-1", "--", "true")
        XCTAssertEqual(off.exit, 1)
        XCTAssertEqual(off.code, "notRunning")
        XCTAssertTrue(off.message.contains("qa-1 is stopped"), off.message)
        rig.qa.statusTimesOut = true
        let unreadable = try await rig.run("vm", "exec", "qa-1", "--", "true")
        XCTAssertEqual(unreadable.code, "notRunning")
        XCTAssertTrue(unreadable.message.contains("could not be read"), unreadable.message)
        rig.qa.statusTimesOut = false
        rig.qa.status = "running (pid 1)"
        let noWay = try await rig.run("vm", "exec", "qa-1", "--", "true")
        XCTAssertEqual(noWay.exit, 1)
        XCTAssertEqual(noWay.code, "noRoute", noWay.json.description)
        XCTAssertTrue(noWay.message.contains("qa-1 is running, but not as a Tart machine"), noWay.message)
        XCTAssertEqual(rig.world.host.execCommands.count, 0)
    }

    func testAGuestAgentThatDoesNotAnswerATimeoutAndAFailingTartAreToldApart() async throws {
        let rig = try await started()
        runs("ci-mac")
        for (defect, exit, code) in [
            (GuestCommandError.Code.guestAgent, Int32(1), "guestAgent"),
            (.timedOut, 75, "timedOut"),
            (.tart, 1, "tart")
        ] {
            rig.world.host.execFailure = GuestCommandError(defect, "injected: \(defect.rawValue)")
            let reply = try await rig.run("vm", "exec", "ci-mac", "--", "true")
            XCTAssertEqual(reply.exit, exit, defect.rawValue)
            XCTAssertEqual(reply.code, code)
            XCTAssertEqual(reply.message, "injected: \(defect.rawValue)")
            XCTAssertFalse(reply.json.keys.contains("result"), "nothing is claimed of a command that did not answer")
        }
    }

    func testWithTheAppClosedTheCommandExits69WithoutReadingItsInput() async throws {
        let rig = try await SlotRig()
        let closed = try await rig.run("vm", "exec", "ci-mac", "--", "true")
        XCTAssertEqual(closed.exit, 69)
        XCTAssertEqual(closed.code, "not-running")
        XCTAssertFalse(rig.inputRead.isRaised, "nothing is read from standard input when no app is there to take it")
    }

    func testUsageIsAnsweredAndFlagsAfterTheDashesAreTheCommandsOwn() async throws {
        let rig = try await started()
        runs("ci-mac")
        for (argv, said) in [
            (["vm", "exec", "ci-mac"], "vm exec needs `--` and a COMMAND after it"),
            (["vm", "exec", "ci-mac", "--"], "vm exec needs `--` and a COMMAND after it"),
            (["vm", "exec", "ci-mac", "--timeout", "0", "--", "true"], "--timeout needs a whole number from 1 to 540"),
            (["vm", "exec", "ci-mac", "--timeout", "541", "--", "true"], "--timeout needs a whole number from 1 to 540")
        ] {
            let reply = try await rig.run(argv)
            XCTAssertEqual(reply.exit, 2, argv.joined(separator: " "))
            XCTAssertEqual(reply.code, "usage")
            XCTAssertTrue(reply.message.contains(said), reply.message)
        }
        XCTAssertEqual(rig.world.host.execCommands.count, 0, "a usage error asks no guest")
        let helped = try await rig.run("vm", "exec", "ci-mac", "--", "git", "--help", "--timeout", "541")
        XCTAssertEqual(helped.exit, 0, "a --help or a flag after -- belongs to the command")
        XCTAssertEqual(rig.world.host.execCommands.last?.command.arguments, ["git", "--help", "--timeout", "541"])
    }
}
