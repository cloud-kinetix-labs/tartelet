import ControlDomain
import ControlProtocol
import Foundation
import SettingsDomain
import VirtualMachineDomain
import XCTest

/// Each read answers with the data the Settings window and the menu bar are handed, and only `vm list` may save anything.
@MainActor
final class ControlServiceTests: XCTestCase {
    func testStatusIsTheMenuBarsReadinessAndReportsSecretsOnlyAsSetOrUnset() async throws {
        let world = World()
        world.settings[pool: .linux, \.virtualMachine] = .virtualMachine("linux-template")
        world.settings[pool: .linux, \.numberOfVirtualMachines] = 3
        world.settings[pool: .linux, \.runnerLabels] = "tartelet-linux"
        world.ssh[.linux]?.username = "runner"
        world.ssh[.linux]?.password = "pa55-never-printed"
        world.gitHub.appId = "424242"
        world.gitHub.privateKey = Data("-----BEGIN KEY never printed-----".utf8)
        world.gitHub.organizationName = "example-org"

        let data = await world.service.handle(ControlRequest(argv: ["status"]))
        let text = try XCTUnwrap(String(bytes: data, encoding: .utf8))
        for secret in ["pa55-never-printed", "424242", "never printed"] {
            XCTAssertFalse(text.contains(secret), "status printed a secret")
        }
        let reply = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(reply["ok"] as? Bool, true)
        XCTAssertEqual(reply["exit"] as? Int, 0)
        XCTAssertEqual((reply["app"] as? [String: Any])?["version"] as? String, "9.9.9")
        let result = try XCTUnwrap(reply["result"] as? [String: Any])
        let pools = try XCTUnwrap(result["pools"] as? [String: [String: Any]])
        for pool in RunnerPool.allCases {
            let state = ConfigurationState(
                pool: pool, settingsStore: world.settings,
                virtualMachineSSHCredentialsStore: try XCTUnwrap(world.ssh[pool]), githubCredentialsStore: world.gitHub
            )
            XCTAssertEqual(pools[pool.rawValue]?["instruction"] as? String, state.shortInstruction, "the menu bar's words for \(pool)")
        }
        XCTAssertEqual(pools["linux"]?["configuration"] as? String, "ready")
        XCTAssertEqual(pools["macOS"]?["configuration"] as? String, "missingVirtualMachine")
        XCTAssertEqual(pools["linux"]?["template"] as? String, "linux-template")
        XCTAssertEqual(pools["linux"]?["count"] as? Int, 3)
        XCTAssertEqual(pools["linux"]?["maximum"] as? Int, 12)
        XCTAssertEqual(pools["linux"]?["sshLogin"] as? String, "set")
        XCTAssertEqual(pools["macOS"]?["sshLogin"] as? String, "unset")
        XCTAssertEqual((pools["linux"]?["runner"] as? [String: Any])?["labels"] as? String, "tartelet-linux")
        let gitHub = try XCTUnwrap(result["gitHub"] as? [String: Any])
        XCTAssertEqual(gitHub["appID"] as? String, "set")
        XCTAssertEqual(gitHub["privateKey"] as? String, "set")
        XCTAssertEqual(gitHub["organization"] as? String, "example-org")
        XCTAssertEqual(result["selectedLibrary"] as? String, world.selectedLibrary)
    }

    func testRunnersServedElsewhereReadAsServedOutsideOnBothPoolsWithNothingElseSet() async throws {
        let world = World()
        for pool in RunnerPool.allCases {
            let state = ConfigurationState(
                pool: pool, settingsStore: world.settings,
                virtualMachineSSHCredentialsStore: try XCTUnwrap(world.ssh[pool]), githubCredentialsStore: world.gitHub
            )
            XCTAssertNotEqual(state.shortInstruction, "Served outside Tartelet", "the flag is off by default")
        }
        world.settings.runnersServedElsewhere = true

        let result = try await world.result("status")
        let pools = try XCTUnwrap(result["pools"] as? [String: [String: Any]])
        for pool in RunnerPool.allCases {
            let state = ConfigurationState(
                pool: pool, settingsStore: world.settings,
                virtualMachineSSHCredentialsStore: try XCTUnwrap(world.ssh[pool]), githubCredentialsStore: world.gitHub
            )
            guard case .servedElsewhere = state else {
                return XCTFail("\(pool) read \(state) with no virtual machine, SSH login or GitHub App")
            }
            XCTAssertEqual(pools[pool.rawValue]?["configuration"] as? String, "servedElsewhere")
            XCTAssertEqual(pools[pool.rawValue]?["instruction"] as? String, "Served outside Tartelet")
        }
    }

    func testCapacityIsTheSettingsEstimateAndWhatIfCountsAreNeverSaved() async throws {
        let world = World()
        world.settings[pool: .macOS, \.virtualMachine] = .virtualMachine("mac-template")
        world.settings[pool: .linux, \.virtualMachine] = .virtualMachine("linux-template")
        world.settings[pool: .macOS, \.numberOfVirtualMachines] = 2
        world.settings[pool: .linux, \.numberOfVirtualMachines] = 4
        let reading = try await world.admission.read(templates: [.macOS: "mac-template", .linux: "linux-template"])

        let saved = try await world.result("capacity")
        let estimate = CapacityEstimate(reading: reading, counts: [.macOS: 2, .linux: 4], maximumCounts: [.macOS: 2, .linux: 12])
        XCTAssertEqual(estimate.decision, .admit)
        XCTAssertEqual((saved["decision"] as? [String: Any])?["state"] as? String, "admit")
        XCTAssertEqual(saved["whatIf"] as? Bool, false)
        XCTAssertEqual(saved["counts"] as? [String: Int], ["macOS": 2, "linux": 4])
        guard case let .fits(linux, _) = estimate.linuxFit(macOSCount: 2) else {
            return XCTFail("the example host fits Linux guests")
        }
        XCTAssertEqual((saved["linuxFit"] as? [String: Any])?["count"] as? Int, linux)
        let cpu = try XCTUnwrap((saved["usage"] as? [[String: Any]])?.first { $0["resource"] as? String == "cpu" })
        let expected = try XCTUnwrap(estimate.usage.first { $0.resource == .cpu })
        XCTAssertEqual(cpu["proposed"] as? UInt64, expected.proposed)
        XCTAssertEqual(cpu["remaining"] as? Int64, expected.remaining)

        let whatIf = try await world.result("capacity", "--linux", "12")
        let large = CapacityEstimate(reading: reading, counts: [.macOS: 2, .linux: 12], maximumCounts: [.macOS: 2, .linux: 12])
        XCTAssertEqual(whatIf["whatIf"] as? Bool, true)
        XCTAssertEqual((whatIf["decision"] as? [String: Any])?["state"] as? String, "hold")
        XCTAssertEqual(whatIf["firstExhausted"] as? String, large.firstExhausted?.description)
        XCTAssertEqual(world.settings[pool: .linux, \.numberOfVirtualMachines], 4, "a what-if count is never saved")

        let tooMany = try await world.run("capacity", "--linux", "13")
        XCTAssertEqual(tooMany["exit"] as? Int, 2)
        XCTAssertEqual((tooMany["error"] as? [String: Any])?["message"] as? String, "Linux allows at most 12 virtual machines")
    }

    func testCapacityWithoutATemplateReportsTheHostAndNoInventedFit() async throws {
        let world = World()
        world.settings[pool: .linux, \.numberOfVirtualMachines] = 2
        let result = try await world.result("capacity")
        XCTAssertEqual((result["decision"] as? [String: Any])?["state"] as? String, "templateMissing")
        XCTAssertEqual((result["host"] as? [String: Any])?["cpus"] as? Int, 18)
        XCTAssertEqual((result["templates"] as? [String: [String: Any]])?["linux"]?["readable"] as? Bool, false)
    }

    func testVMListRunsTheWindowsDiscoveryAndGivesItsReasons() async throws {
        let world = World()
        let qa = "/Volumes/QA/tart-home"
        world.host.libraries = [world.selectedLibrary: [:], qa: ["qa-desk": .running]]
        world.host.running = [ManualMachineID(library: qa, name: "qa-desk")]

        let result = try await world.result("vm", "list")
        let machines = try XCTUnwrap(result["machines"] as? [[String: Any]])
        XCTAssertEqual(machines.map { $0["name"] as? String }, ["qa-desk"])
        let machine = try XCTUnwrap(world.manualMachines.machines.first)
        XCTAssertEqual(machines[0]["ownership"] as? String, "external")
        XCTAssertEqual(machines[0]["state"] as? String, "running")
        XCTAssertEqual(machines[0]["available"] as? [String], ["open"])
        XCTAssertEqual((machines[0]["unavailable"] as? [String: String])?["start"], machine.unavailableReason(.start))
        XCTAssertEqual(world.manualStore.saves, 1, "discovery saves the guest it found, as the Settings window does")
    }

    func testNoReadOtherThanVMListWritesTheManualListTheSettingsOrHistory() async throws {
        let world = World()
        let qa = "/Volumes/QA/tart-home"
        world.host.libraries = [world.selectedLibrary: [:], qa: ["qa-desk": .running]]
        world.host.running = [ManualMachineID(library: qa, name: "qa-desk")]
        world.settings[pool: .linux, \.virtualMachine] = .virtualMachine("linux-template")
        world.settings[pool: .linux, \.numberOfVirtualMachines] = 1
        let settingsBefore = world.defaults.dictionaryRepresentation().filter { !$0.key.hasPrefix("NS") && !$0.key.hasPrefix("Apple") }.keys.sorted()
        let valuesBefore = settingsBefore.map { String(describing: world.defaults.object(forKey: $0)) }

        for argv in [
            ["status"], ["capacity"], ["capacity", "--macos", "1"], ["history"], ["version"], ["settings", "get"],
            ["events"], ["logs", "export"], ["allocation", "check"], ["analytics", "host"], ["analytics", "job", "1"],
            ["analytics", "steps"], ["analytics", "tests"],
            ["analytics", "cache"], ["analytics", "selective"], ["analytics", "snapshot"],
            ["tasks"], ["tasks", "--all"], ["audit"], ["hooks", "list"]
        ] {
            let data = await world.service.handle(ControlRequest(argv: argv))
            XCTAssertNotNil(try JSONSerialization.jsonObject(with: data), argv.joined(separator: " "))
        }

        XCTAssertEqual(world.manualStore.saves, 0, "only vm list may save the manual list")
        XCTAssertEqual(world.host.libraryReads, 0, "no other read runs tart against a library")

        world.host.libraries = [world.selectedLibrary: [:], qa: ["qa-desk": .running]]
        let images = await world.service.handle(ControlRequest(argv: ["images", "list"]))
        XCTAssertNotNil(try JSONSerialization.jsonObject(with: images))
        XCTAssertEqual(world.manualStore.saves, 0, "images list does not add machines to the manual VM list")
        XCTAssertGreaterThan(world.host.libraryReads, 0, "images list reads the libraries Tartelet already knows")
        XCTAssertEqual(world.historyClient.calls, 0, "history never imports from GitHub")
        XCTAssertTrue(world.historyStore.ledger?.jobs.isEmpty ?? true, "reads do not import or rewrite job history")
        XCTAssertEqual(settingsBefore.map { String(describing: world.defaults.object(forKey: $0)) }, valuesBefore)
    }

    func testHistoryIsTheReportThePaneShows() async throws {
        let world = World()
        world.history.record(VirtualMachineLifecycleEvent(kind: .fleetStarted, slot: "", template: "linux-template"), pool: .linux)
        let result = try await world.result("history")
        world.history.refreshReport()
        XCTAssertEqual(result["state"] as? String, "notImported")
        XCTAssertEqual(result["repositories"] as? [String], world.history.report.repositories)
        XCTAssertEqual((result["gaps"] as? [[String: Any]])?.first?["kind"] as? String, "notImported")
        XCTAssertEqual(Set((result["pools"] as? [String: Any])?.keys ?? [:].keys), ["macOS", "linux"])
    }

    func testUsageErrorsExitTwoWithTheUsage() async throws {
        let world = World()
        let unknown = try await world.run("vm", "delete", "qa-desk")
        XCTAssertEqual(unknown["exit"] as? Int, 2)
        XCTAssertEqual(unknown["ok"] as? Bool, false)
        XCTAssertEqual((unknown["error"] as? [String: Any])?["code"] as? String, "usage")
        let badFlag = try await world.run("capacity", "--linux", "-1")
        XCTAssertEqual((badFlag["error"] as? [String: Any])?["message"] as? String, "--linux needs a whole number, 0 or more")
        let extra = try await world.run("status", "--verbose")
        XCTAssertEqual((extra["error"] as? [String: Any])?["message"] as? String, "status does not take --verbose. Usage: tartelet status")
        let nameless = try await world.run("vm", "start")
        XCTAssertEqual(nameless["exit"] as? Int, 2)
        let missingName = (nameless["error"] as? [String: Any])?["message"] as? String
        XCTAssertEqual(missingName, "vm start needs NAME. Usage: tartelet vm start <NAME>")
        let unlisted = try await world.run("vm", "start", "nobody")
        XCTAssertEqual(unlisted["exit"] as? Int, 2)
        XCTAssertEqual((unlisted["error"] as? [String: Any])?["code"] as? String, "notFound")
    }

    func testOnlyVMStartStopExecAndTheSlotsChangesAreMarkedAsWrites() {
        XCTAssertEqual(ControlCommands.all.filter(\.writes).map(\.name), [
            "vm start", "vm stop", "pool start", "pool stop", "pool drain",
            "vm exec", "vm copy-file", "ssh-config", "vm add", "vm copy", "vm remove", "vm protect", "vm launcher", "vm prune",
            "slots role add", "slots role remove", "slots role restart", "slots set", "slots switch", "slots drain", "slots use",
            "slots cancel", "slots preset save", "slots preset remove", "settings set",
            "auth set", "auth clear", "daemon start", "daemon stop",
            "history import", "allocation apply", "analytics report", "analytics fleet",
            "analytics autotune enable", "analytics autotune disable", "analytics autotune run",
            "hooks set", "hooks remove", "hooks test"
        ])
    }

    func testLauncherVMIsListedWithoutALibraryAndOffersStartAndShutDownByState() async throws {
        let world = World()
        let vm = world.launcher.add(.example())
        try await world.manualMachines.addLauncher(.example())
        var machine = try await world.launcherListing()
        XCTAssertEqual(machine["ownership"] as? String, "launcher")
        XCTAssertEqual(machine["state"] as? String, "stopped")
        XCTAssertNil(machine["library"])
        XCTAssertEqual(machine["inSelectedLibrary"] as? Bool, false)
        XCTAssertEqual(machine["available"] as? [String], ["start"])
        XCTAssertEqual((machine["spec"] as? [String: Any])?["cpus"] as? Int, 2)
        vm.status = "running (pid 7)"
        machine = try await world.launcherListing()
        XCTAssertEqual(machine["available"] as? [String], ["shutDown"])
        XCTAssertEqual((machine["unavailable"] as? [String: String])?["start"], "It is already running")
    }

    func testVMListShowsALauncherOwnedGuestOnceAndLeavesOtherGuestsOutsideTart() async throws {
        let world = World()
        world.launcher.add(.example(), status: "running (pid 1)")
        let size = GuestSpec(os: .other, cpuCount: 4, memoryBytes: 16 << 30)
        world.host.otherGuests = [
            RunningGuest(vmDirectory: "process 7", spec: size, displayName: "Example"),
            RunningGuest(vmDirectory: "process 9", spec: size, displayName: "Unrelated")
        ]
        try await world.manualMachines.addLauncher(.example(guestName: "Example"))
        let result = try await world.result("vm", "list")
        let machines = try XCTUnwrap(result["machines"] as? [[String: Any]])
        XCTAssertEqual(machines.map { $0["name"] as? String }, ["example-vm"])
        let others = try XCTUnwrap(result["otherGuests"] as? [[String: Any]])
        XCTAssertEqual(others.map { $0["name"] as? String }, ["Unrelated"], "the owned guest is not listed twice")
        XCTAssertEqual((machines[0]["spec"] as? [String: Any])?["cpus"] as? Int, 4)
    }

    func testVMStartRunsTheSameGateAsTheWindowAndNamesTheReasonsWhenRefused() async throws {
        let world = World()
        world.launcher.add(.example())
        try await world.manualMachines.addLauncher(.example())
        world.manualAdmission.refusal = [.memoryPressure(.critical)]
        let refused = try await world.run("vm", "start", "example-vm")
        XCTAssertEqual(refused["exit"] as? Int, 1)
        let error = try XCTUnwrap(refused["error"] as? [String: Any])
        XCTAssertEqual(error["code"] as? String, "capacity")
        XCTAssertEqual(error["reasons"] as? [String], ["Memory pressure is critical"])
        let startCommand = LauncherMachine.example().startCommand
        XCTAssertFalse(world.launcher.ran.contains(startCommand), "a refused start runs nothing")

        world.manualAdmission.refusal = nil
        let started = try await world.result("vm", "start", "example-vm")
        XCTAssertEqual(started["name"] as? String, "example-vm")
        XCTAssertEqual(started["action"] as? String, "start")
        XCTAssertEqual(started["state"] as? String, "running")
        XCTAssertEqual(world.manualAdmission.admittedSpecs.count, 2)
    }

    func testAStartWhoseCommandWentAwayBeforeItRanChangesNothing() async throws {
        let world = World()
        world.launcher.add(.example())
        try await world.manualMachines.addLauncher(.example())
        let request = Task { await world.service.handle(ControlRequest(argv: ["vm", "start", "example-vm"])) }
        request.cancel()
        let data = await request.value
        let reply = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual((reply["error"] as? [String: Any])?["code"] as? String, "cancelled")
        XCTAssertEqual(world.manualAdmission.checks, 0, "not even the capacity check ran")
        XCTAssertFalse(world.launcher.ran.contains(LauncherMachine.example().startCommand))
    }

    func testAStartWhoseCommandWentAwayDuringTheCapacityCheckLaunchesNothing() async throws {
        let world = World()
        world.launcher.add(.example())
        try await world.manualMachines.addLauncher(.example())
        world.manualAdmission.delay = .milliseconds(150)
        let request = Task { await world.service.handle(ControlRequest(argv: ["vm", "start", "example-vm"])) }
        while world.manualAdmission.checks == 0 {
            try await Task.sleep(for: .milliseconds(5))
        }
        request.cancel()
        let data = await request.value
        let reply = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual((reply["error"] as? [String: Any])?["code"] as? String, "cancelled")
        XCTAssertFalse(world.launcher.ran.contains(LauncherMachine.example().startCommand), "the start command must not run later")
        XCTAssertEqual(world.manualAdmission.held, [], "the reservation is given back")
        let listing = try await world.launcherListing()
        XCTAssertEqual(listing["state"] as? String, "stopped")
    }

    func testASecondStartOfAVMThatIsStartingIsRefusedByName() async throws {
        let world = World()
        world.launcher.add(.example())
        try await world.manualMachines.addLauncher(.example())
        world.manualAdmission.delay = .milliseconds(150)
        let first = Task { await world.service.handle(ControlRequest(argv: ["vm", "start", "example-vm"])) }
        while world.manualAdmission.checks == 0 {
            try await Task.sleep(for: .milliseconds(5))
        }
        let second = try await world.run("vm", "start", "example-vm")
        XCTAssertEqual(second["exit"] as? Int, 1)
        let error = try XCTUnwrap(second["error"] as? [String: Any])
        XCTAssertEqual(error["code"] as? String, "inProgress")
        XCTAssertTrue((error["message"] as? String ?? "").hasPrefix("example-vm: It is already starting"))
        _ = await first.value
        XCTAssertEqual(world.manualAdmission.checks, 1, "the second start never reached the capacity check")
        XCTAssertEqual(world.launcher.ran.filter { $0 == LauncherMachine.example().startCommand }.count, 1)
    }

    func testVMStopWaitsForStoppedAndReportsAStuckOrHungStopByName() async throws {
        let world = World()
        let vm = world.launcher.add(.example(), status: "running (pid 7)")
        try await world.manualMachines.addLauncher(.example())
        let stopped = try await world.result("vm", "stop", "example-vm")
        XCTAssertEqual(stopped["state"] as? String, "stopped")
        XCTAssertEqual(stopped["action"] as? String, "stop")

        vm.status = "running (pid 8)"
        vm.stopStops = false
        let stuck = try await world.run("vm", "stop", "example-vm")
        XCTAssertEqual(stuck["exit"] as? Int, 1)
        XCTAssertEqual((stuck["error"] as? [String: Any])?["code"] as? String, "stillRunning")
        let stuckMessage = (stuck["error"] as? [String: Any])?["message"] as? String ?? ""
        XCTAssertTrue(stuckMessage.hasPrefix("example-vm is still running"))

        vm.stopTimesOut = true
        let hung = try await world.run("vm", "stop", "example-vm")
        XCTAssertEqual(hung["exit"] as? Int, 75)
        XCTAssertEqual((hung["error"] as? [String: Any])?["code"] as? String, "timedOut")
        let hungMessage = (hung["error"] as? [String: Any])?["message"] as? String ?? ""
        XCTAssertTrue(hungMessage.contains("stop command of example-vm"))

        vm.stopTimesOut = false
        vm.stopExit = 3
        vm.stopOutput = "refusing to stop example-vm, it is in use\n"
        let refusing = try await world.run("vm", "stop", "example-vm")
        XCTAssertEqual(refusing["exit"] as? Int, 1)
        XCTAssertTrue(((refusing["error"] as? [String: Any])?["message"] as? String ?? "").contains("it is in use"))
    }
}

private extension World {
    func launcherListing() async throws -> [String: Any] {
        let result = try await self.result("vm", "list")
        let machines = try XCTUnwrap(result["machines"] as? [[String: Any]])
        return try XCTUnwrap(machines.first { $0["name"] as? String == "example-vm" })
    }
}
