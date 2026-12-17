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

        for argv in [["status"], ["capacity"], ["capacity", "--macos", "1"], ["history"], ["version"], ["schema"], ["help"]] {
            let data = await world.service.handle(ControlRequest(argv: argv))
            XCTAssertNotNil(try JSONSerialization.jsonObject(with: data), argv.joined(separator: " "))
        }

        XCTAssertEqual(world.manualStore.saves, 0, "only vm list may save the manual list")
        XCTAssertEqual(world.host.libraryReads, 0, "no other read runs tart against a library")
        XCTAssertEqual(world.historyStore.saves, 0)
        XCTAssertEqual(world.historyClient.calls, 0, "history never imports from GitHub")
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
        let unknown = try await world.run("vm", "start", "qa-desk")
        XCTAssertEqual(unknown["exit"] as? Int, 2)
        XCTAssertEqual(unknown["ok"] as? Bool, false)
        XCTAssertEqual((unknown["error"] as? [String: Any])?["code"] as? String, "usage")
        let badFlag = try await world.run("capacity", "--linux", "-1")
        XCTAssertEqual((badFlag["error"] as? [String: Any])?["message"] as? String, "--linux needs a whole number, 0 or more")
        let extra = try await world.run("status", "--verbose")
        XCTAssertEqual((extra["error"] as? [String: Any])?["message"] as? String, "status does not take --verbose. Usage: tartelet status")
    }
}
