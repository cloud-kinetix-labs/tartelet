import ControlProtocol
import Foundation
import VirtualMachineDomain
import VirtualMachineTestSupport
import XCTest

/// The host as a place, the run role's findings, and the tables, through the shipped helper.
@MainActor
final class CLIBinaryHarnessLayoutHostTests: LayoutHarnessTestCase {
    func testInventoryReportsMissingLibraryWithoutLosingOtherMachines() async throws {
        let (rig, harness) = try await started()
        let host = rig.world.host
        host.libraries[SlotRig.lab]?["lab spare"] = .running
        host.running.append(ManualMachineID(library: SlotRig.lab, name: "lab spare"))
        try await seedOldNames(rig)
        let saved = rig.world.manualStore.saved
        let saves = rig.world.manualStore.saves
        let library = host.libraries.removeValue(forKey: SlotRig.lab)
        host.running.removeAll { $0.library == SlotRig.lab }
        host.deletedLibraries.insert(SlotRig.lab)

        let commands = [["images", "list"], ["layout", "check"], ["layout", "plan", "--dry-run"], ["layout", "size"]]
        for arguments in commands {
            let reply = try await run(harness, arguments + ["--json"])
            XCTAssertEqual(reply.exit, 0, "\(arguments) \(reply.stdoutText)")
            guard reply.exit == 0 else {
                continue
            }
            try await assertMatchesResultSchema(harness, reply, command: Array(arguments.prefix(2)))
            let stale = try XCTUnwrap(reply.result["staleReferences"] as? [[String: String]])
            XCTAssertEqual(stale, [
                ["name": "lab spare", "library": SlotRig.lab, "fix": "tartelet vm remove 'lab spare'"],
                ["name": "lab-2", "library": SlotRig.lab, "fix": "tartelet vm remove lab-2"]
            ])
            let rows = try XCTUnwrap((reply.result["machines"] ?? reply.result["places"] ?? reply.result["pools"]) as? [[String: Any]])
            let names = rows.compactMap { ($0["name"] ?? $0["template"]) as? String }
            XCTAssertTrue(names.contains("mac-template"), "\(arguments) \(names)")
            XCTAssertFalse(names.contains("lab-2"))

            let text = try await harness.run(arguments + ["--text"])
            XCTAssertEqual(text.exit, 0, text.stdoutText)
            XCTAssertTrue(text.stdoutText.hasPrefix("WHERE"), text.stdoutText)
            XCTAssertTrue(text.stdoutText.contains(SlotRig.lab), text.stdoutText)
            XCTAssertTrue(text.stdoutText.contains("tartelet vm remove lab-2"), text.stdoutText)
            XCTAssertTrue(text.stdoutText.contains("tartelet vm remove 'lab spare'"), text.stdoutText)
            XCTAssertTrue(text.stdoutText.contains("Remount"), text.stdoutText)
            if arguments.first == "layout" {
                XCTAssertTrue(text.stdoutText.hasSuffix("Add --json for the full reply.\n"), text.stdoutText)
            }
        }
        XCTAssertEqual(rig.world.manualStore.saves, saves)
        XCTAssertEqual(rig.world.manualStore.saved, saved)
        XCTAssertTrue(host.deleted.isEmpty)

        host.deletedLibraries.remove(SlotRig.lab)
        host.libraries[SlotRig.lab] = library
        let restored = try await run(harness, ["images", "list"])
        XCTAssertEqual((restored.result["staleReferences"] as? [[String: String]])?.count, 0)
        XCTAssertTrue((restored.result["machines"] as? [[String: Any]] ?? []).contains { $0["name"] as? String == "lab-2" })
    }

    func testRemovingADeletedLibraryReferenceOnlyForgetsTheRequestedVM() async throws {
        let (rig, harness) = try await started()
        let host = rig.world.host
        host.libraries[SlotRig.lab]?["spare"] = .running
        host.running.append(ManualMachineID(library: SlotRig.lab, name: "spare"))
        try await seedOldNames(rig)
        host.libraries[SlotRig.lab] = nil
        host.running = [ManualMachineID(library: "/Volumes/Other", name: "unlisted")]
        host.deletedLibraries.insert(SlotRig.lab)
        let store = rig.world.manualStore
        var expected = store.saved
        let saves = store.saves
        let dry = try await run(harness, ["vm", "remove", "lab-2", "--dry-run"])
        XCTAssertEqual(dry.exit, 0, dry.stdoutText)
        XCTAssertEqual(store.saves, saves)
        XCTAssertEqual(store.saved, expected)
        let removed = try await run(harness, ["vm", "remove", "lab-2"])
        XCTAssertEqual(removed.exit, 0, removed.stdoutText)
        XCTAssertEqual(removed.result["files"] as? String, "kept")
        let target = ManualMachineID(library: SlotRig.lab, name: "lab-2")
        expected.references.removeAll { $0.id == target }
        expected.dismissed.append(target)
        XCTAssertEqual(store.saved, expected)
        XCTAssertEqual(store.saves, saves + 1)
        XCTAssertTrue(host.deleted.isEmpty)
        let after = try await run(harness, ["images", "list"])
        XCTAssertEqual((after.result["staleReferences"] as? [[String: String]])?.compactMap { $0["name"] }, ["spare"])
    }

    func testRemovingAnOfflineReferenceClearsTheWarningAndKeepsFiles() async throws {
        let (rig, harness) = try await started()
        try await seedOldNames(rig)
        rig.world.host.libraries[SlotRig.lab] = nil
        rig.world.host.running.removeAll { $0.library == SlotRig.lab }

        try rig.world.manualMachines.setProtected("lab-2", true)
        let protected = try await harness.run(["images", "list", "--text"])
        XCTAssertEqual(protected.exit, 0)
        XCTAssertTrue(protected.stdoutText.contains("lab-2 is protected."), protected.stdoutText)
        XCTAssertFalse(protected.stdoutText.contains("vm remove"), protected.stdoutText)
        try rig.world.manualMachines.setProtected("lab-2", false)

        let before = try await run(harness, ["images", "list"])
        let warnings = try XCTUnwrap(before.result["staleReferences"] as? [[String: String]])
        XCTAssertEqual(warnings.first?["fix"], "tartelet vm remove lab-2")
        let removed = try await run(harness, ["vm", "remove", "lab-2"])
        XCTAssertEqual(removed.exit, 0, removed.stdoutText)
        XCTAssertEqual(removed.result["files"] as? String, "kept")
        XCTAssertTrue(rig.world.host.deleted.isEmpty)
        let after = try await run(harness, ["images", "list"])
        XCTAssertEqual((after.result["staleReferences"] as? [[String: String]])?.count, 0)
    }

    func testMissingLibraryOfAHiddenGuestDoesNotSuggestRemovingItsLauncher() async throws {
        let (rig, harness) = try await started()
        try await seedOldNames(rig)
        try await rig.world.manualMachines.addLauncher(.example("lab-2"))
        rig.world.host.libraries[SlotRig.lab] = nil
        let reply = try await run(harness, ["images", "list"])
        XCTAssertEqual(reply.exit, 0, reply.stdoutText)
        XCTAssertEqual((reply.result["staleReferences"] as? [[String: String]])?.count, 0)
        let rows = try XCTUnwrap(reply.result["machines"] as? [[String: Any]])
        XCTAssertEqual(rows.filter { $0["name"] as? String == "lab-2" }.count, 1)
    }

    func testEveryListingNamesTheHostAsItsOwnRowBesideTheVMs() async throws {
        let (rig, harness) = try await started()
        try await seedOldNames(rig)

        let images = try await run(harness, ["images", "list"])
        let vms = try XCTUnwrap(images.result["machines"] as? [[String: Any]])
        XCTAssertTrue(vms.allSatisfy { $0["where"] as? String == "vm" }, "machines stays the local machines only: \(vms)")
        let machines = try XCTUnwrap(images.result["places"] as? [[String: Any]])
        XCTAssertEqual(machines.count, vms.count + 1)
        XCTAssertEqual(machines.first?["where"] as? String, "host", "the host is the first row: \(machines)")
        XCTAssertEqual(machines.first?["use"] as? String, "host")
        XCTAssertEqual(machines.filter { $0["where"] as? String == "host" }.count, 1)
        XCTAssertTrue(machines.dropFirst().allSatisfy { $0["where"] as? String == "vm" })
        XCTAssertNotNil(machines.first?["cpus"] as? Int)
        try await assertMatchesResultSchema(harness, images, command: ["images", "list"])

        for words in [["capacity"], ["status"], ["slots"]] {
            let reply = try await run(harness, words)
            let places = try XCTUnwrap(reply.result["places"] as? [[String: Any]], "\(words): \(reply.stdoutText)")
            XCTAssertEqual(places.first?["where"] as? String, "host", "\(words)")
            XCTAssertEqual(places.filter { $0["where"] as? String == "host" }.count, 1, "\(words)")
            XCTAssertTrue(places.dropFirst().allSatisfy { $0["where"] as? String == "vm" }, "\(words)")
            try await assertMatchesResultSchema(harness, reply, command: words)
        }
    }

    func testLayoutCheckSaysWhichStagesNeedTheHost() async throws {
        let (rig, harness) = try await started()
        try await seedOldNames(rig)

        let plain = try await run(harness, ["layout", "check"])
        XCTAssertNil(plain.result["host"], "no traits, no stage verdicts")

        let reply = try await run(harness, ["layout", "check", "--needs", "hypervisor,keychain"])
        try await assertMatchesResultSchema(harness, reply, command: ["layout", "check"])
        let needs = try XCTUnwrap(reply.result["host"] as? [String: Any])
        XCTAssertEqual(needs["traits"] as? [String], ["hypervisor", "keychain"])
        let stages = try XCTUnwrap(needs["stages"] as? [[String: Any]])
        let runsOn = Dictionary(uniqueKeysWithValues: stages.map { ($0["stage"] as? String ?? "", $0["runsOn"] as? String ?? "") })
        XCTAssertEqual(runsOn, ["build": "vm", "unit-tests": "vm", "ci": "vm", "e2e": "host", "release": "host"])
        XCTAssertNotNil((needs["reserve"] as? [String: Any])?["cpus"] as? Int)

        let plan = try await run(harness, ["layout", "plan", "--dry-run", "--needs", "usb"])
        try await assertMatchesResultSchema(harness, plan, command: ["layout", "plan"])
        XCTAssertEqual((plan.result["host"] as? [String: Any])?["traits"] as? [String], ["usb"])
    }

    func testLayoutCheckReadsTheTraitsFromAProjectFolder() async throws {
        let (rig, harness) = try await started()
        try await seedOldNames(rig)
        let project = FileManager.default.temporaryDirectory.appending(path: "layout-project-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: project.appending(path: "App"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: project) }
        try "<key>com.apple.security.virtualization</key>".write(
            to: project.appending(path: "App/App.entitlements"), atomically: true, encoding: .utf8
        )
        try "xcrun notarytool submit app.zip".write(to: project.appending(path: "release.sh"), atomically: true, encoding: .utf8)

        let reply = try await run(harness, ["layout", "check", "--project", project.path(percentEncoded: false)])
        let needs = try XCTUnwrap(reply.result["host"] as? [String: Any], reply.stdoutText)
        XCTAssertEqual(needs["traits"] as? [String], ["hypervisor", "keychain"])
        XCTAssertEqual(needs["evidence"] as? [String], ["hypervisor: App/App.entitlements", "keychain: release.sh"])
    }

    func testAnUnknownTraitOrAMissingProjectIsRefused() async throws {
        let (_, harness) = try await started()
        let unknown = try await run(harness, ["layout", "check", "--needs", "hypervisor,wifi"])
        XCTAssertEqual(unknown.exit, 2, unknown.stdoutText)
        XCTAssertTrue((unknown.error?["message"] as? String ?? "").contains("wifi"))
        let missing = try await run(harness, ["layout", "check", "--project", "/no/such/folder"])
        XCTAssertEqual(missing.exit, 1, missing.stdoutText)
        XCTAssertEqual(missing.code, "projectUnreadable")
    }

    func testARunVMThatIsNotProtectedIsAFindingWithTheFixAndProtectingItClearsIt() async throws {
        let (rig, harness) = try await started()
        let library = rig.world.selectedLibrary
        rig.world.host.libraries[library, default: [:]]["run-lnx-01"] = .stopped
        rig.world.host.specs["run-lnx-01"] = GuestSpec(os: .linux, cpuCount: 2, memoryBytes: 4 << 30)
        try await rig.world.manualMachines.addReference(library: library, name: "run-lnx-01")

        let before = try await run(harness, ["layout", "check"])
        let problems = try XCTUnwrap(before.result["problems"] as? [[String: Any]])
        XCTAssertEqual(problems.first?["machine"] as? String, "run-lnx-01", before.stdoutText)
        XCTAssertEqual(problems.first?["fix"] as? String, "tartelet vm protect run-lnx-01 on")
        XCTAssertFalse((before.result["missing"] as? [String] ?? []).contains("run"), "a run VM is never missing")

        let protected = try await run(harness, ["vm", "protect", "run-lnx-01", "on"])
        XCTAssertEqual(protected.exit, 0, protected.stdoutText)
        let after = try await run(harness, ["layout", "check"])
        XCTAssertEqual((after.result["problems"] as? [[String: Any]])?.count, 0, after.stdoutText)
    }

    func testTablesOnRequestAndJSONOtherwise() async throws {
        let (rig, harness) = try await started()
        try await seedOldNames(rig)

        let piped = try await harness.run(["layout", "check"])
        XCTAssertEqual(piped.json["ok"] as? Bool, true, "a pipe gets JSON: \(piped.stdoutText)")

        let text = try await harness.run(["layout", "check", "--text", "--needs", "hypervisor"])
        XCTAssertEqual(text.exit, 0)
        let lines = text.stdoutText.split(separator: "\n").map(String.init)
        XCTAssertTrue(lines.first?.hasPrefix("WHERE") == true, text.stdoutText)
        XCTAssertTrue(lines.dropFirst().first?.hasPrefix("host") == true, "the host is the first row: \(text.stdoutText)")
        XCTAssertTrue(text.stdoutText.contains("e2e") && text.stdoutText.contains("host"), text.stdoutText)

        let json = try await harness.run(["layout", "check", "--json"])
        XCTAssertEqual(json.json["ok"] as? Bool, true)

        let images = try await harness.run(["images", "list", "--text"])
        XCTAssertTrue(images.stdoutText.hasPrefix("WHERE"), images.stdoutText)
        XCTAssertTrue(images.stdoutText.contains("mac-template"), images.stdoutText)
    }
}
