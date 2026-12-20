import ControlProtocol
import Foundation
import VirtualMachineDomain
import XCTest

/// `ssh-config` through the shipped `tartelet` binary, the control socket, and real temporary SSH files.
@MainActor
final class SSHConfigCLIBinaryHarnessTests: XCTestCase {
    private static let plantedPassword = "planted-ssh-password-NEVER-WRITE-4b91"
    private static let plantedUsername = "guest-admin"

    private var rig: SlotRig?
    private var harness: CLIBinaryHarness?

    override func tearDown() async throws {
        rig?.stopServer()
        rig = nil
        harness = nil
        try await super.tearDown()
    }

    private func started() async throws -> (SlotRig, CLIBinaryHarness) {
        let binary = try CLIBinaryHarness.requireBinary()
        let rig = try await SlotRig()
        try FileManager.default.createDirectory(at: rig.world.sshFolder, withIntermediateDirectories: true)
        rig.startServer()
        self.rig = rig
        let harness = CLIBinaryHarness(binary: binary, socketPath: rig.socket)
        self.harness = harness
        return (rig, harness)
    }

    private func run(
        _ harness: CLIBinaryHarness, _ arguments: [String], file: StaticString = #filePath, line: UInt = #line
    ) async throws -> CLIBinaryHarness.Reply {
        let reply = try await harness.run(arguments)
        CLIEnvelope.assertValid(reply, file: file, line: line)
        return reply
    }

    private func markRunning(_ rig: SlotRig, _ name: String, ip: String) {
        rig.world.host.libraries[rig.world.selectedLibrary, default: [:]][name] = .running
        let id = ManualMachineID(library: rig.world.selectedLibrary, name: name)
        if !rig.world.host.running.contains(id) {
            rig.world.host.running.append(id)
        }
        rig.world.host.ipAddresses[name] = ip
    }

    private func contents(of url: URL) throws -> String {
        try String(contentsOf: url, encoding: .utf8)
    }

    private func assertNoSecret(
        _ text: String, file: StaticString = #filePath, line: UInt = #line
    ) {
        XCTAssertFalse(text.contains(Self.plantedPassword), "a password was written or printed", file: file, line: line)
    }

    private func assertNoPasswordWord(
        _ text: String, file: StaticString = #filePath, line: UInt = #line
    ) {
        XCTAssertFalse(
            text.lowercased().contains("password"),
            "SSH configuration mentioned a password",
            file: file, line: line
        )
    }

    func testPrintReturnsEntriesForManualAndRoleVMsWithoutWriting() async throws {
        let (rig, harness) = try await started()
        markRunning(rig, "ci-mac", ip: "192.168.64.21")
        rig.world.ssh[.macOS]?.username = Self.plantedUsername
        rig.world.ssh[.macOS]?.password = Self.plantedPassword
        let tagged = try await run(harness, ["slots", "role", "add", "ci-mac"])
        XCTAssertEqual(tagged.exit, 0, tagged.stdoutText)
        let savesBefore = rig.world.manualStore.saves

        let reply = try await run(harness, ["ssh-config", "--print"])
        XCTAssertEqual(reply.exit, 0, reply.stdoutText)
        let config = try XCTUnwrap(reply.result["config"] as? String)
        XCTAssertTrue(config.contains("Host ci-mac"), config)
        XCTAssertTrue(config.contains("HostName 192.168.64.21"), config)
        XCTAssertTrue(config.contains("User \(Self.plantedUsername)"), config)
        XCTAssertTrue(config.contains("linux-1"), "known stopped VMs are listed: \(config)")
        XCTAssertFalse(FileManager.default.fileExists(atPath: rig.world.sshConfigGenerated.path), "--print writes nothing")
        XCTAssertFalse(FileManager.default.fileExists(atPath: rig.world.userSSHConfig.path), "--print writes nothing")
        XCTAssertEqual(rig.world.manualStore.saves, savesBefore, "--print does not save the manual VM list")
        assertNoSecret(config)
        assertNoPasswordWord(config)
        assertNoSecret(reply.stdoutText)
        assertNoSecret(rig.logs.text)
    }

    func testWriteCreatesTarteletSSHConfigAndReportsItsPath() async throws {
        let (rig, harness) = try await started()
        markRunning(rig, "ci-mac", ip: "192.168.64.21")
        rig.world.ssh[.macOS]?.username = Self.plantedUsername
        rig.world.ssh[.macOS]?.password = Self.plantedPassword

        let savesBefore = rig.world.manualStore.saves
        let reply = try await run(harness, ["ssh-config"])
        XCTAssertEqual(reply.exit, 0, reply.stdoutText)
        XCTAssertEqual(reply.result["path"] as? String, rig.world.sshConfigGenerated.path)
        XCTAssertEqual(reply.result["written"] as? Bool, true)
        XCTAssertEqual(rig.world.manualStore.saves, savesBefore, "ssh-config does not save the manual VM list")
        let written = try contents(of: rig.world.sshConfigGenerated)
        XCTAssertTrue(written.contains("Host ci-mac"), written)
        XCTAssertTrue(written.contains("HostName 192.168.64.21"), written)
        XCTAssertTrue(written.contains("User \(Self.plantedUsername)"), written)
        XCTAssertFalse(FileManager.default.fileExists(atPath: rig.world.userSSHConfig.path), "write does not touch the user's SSH config")
        assertNoSecret(written)
        assertNoPasswordWord(written)
        assertNoSecret(reply.stdoutText)
    }

    func testAddressChangeUpdatesEntriesAndStoppedVMsAreMarked() async throws {
        let (rig, harness) = try await started()
        markRunning(rig, "ci-mac", ip: "192.168.64.21")
        rig.world.ssh[.macOS]?.username = Self.plantedUsername

        let first = try await run(harness, ["ssh-config"])
        XCTAssertEqual(first.exit, 0, first.stdoutText)
        XCTAssertTrue(try contents(of: rig.world.sshConfigGenerated).contains("HostName 192.168.64.21"))

        rig.world.host.ipAddresses["ci-mac"] = "192.168.64.88"
        let kept = try await run(harness, ["status"])
        XCTAssertEqual(kept.exit, 0, kept.stdoutText)
        let afterKeep = try contents(of: rig.world.sshConfigGenerated)
        XCTAssertTrue(afterKeep.contains("HostName 192.168.64.88"), "Tartelet keeps the file current: \(afterKeep)")
        XCTAssertFalse(afterKeep.contains("HostName 192.168.64.21"), afterKeep)

        let updated = try await run(harness, ["ssh-config"])
        XCTAssertEqual(updated.exit, 0, updated.stdoutText)
        let afterAddress = try contents(of: rig.world.sshConfigGenerated)
        XCTAssertTrue(afterAddress.contains("HostName 192.168.64.88"), afterAddress)
        XCTAssertFalse(afterAddress.contains("HostName 192.168.64.21"), afterAddress)

        rig.world.host.libraries[rig.world.selectedLibrary]?["ci-mac"] = .stopped
        rig.world.host.running.removeAll { $0.name == "ci-mac" }
        let stopped = try await run(harness, ["ssh-config"])
        XCTAssertEqual(stopped.exit, 0, stopped.stdoutText)
        let afterStop = try contents(of: rig.world.sshConfigGenerated)
        XCTAssertTrue(afterStop.contains("ci-mac"), afterStop)
        XCTAssertTrue(afterStop.contains("stopped"), "stopped VMs are marked: \(afterStop)")
        XCTAssertFalse(afterStop.contains("Host ci-mac"), "a stopped VM has no Host block: \(afterStop)")
        XCTAssertFalse(afterStop.contains("HostName 192.168.64.88"), afterStop)
    }

    func testInstallAddsOneIncludeKeepsABackupAndIsIdempotent() async throws {
        let (rig, harness) = try await started()
        markRunning(rig, "ci-mac", ip: "192.168.64.21")
        let original = "Host keep-me\n  User alice\n"
        try original.write(to: rig.world.userSSHConfig, atomically: true, encoding: .utf8)

        let installed = try await run(harness, ["ssh-config", "--install"])
        XCTAssertEqual(installed.exit, 0, installed.stdoutText)
        XCTAssertEqual(installed.result["installed"] as? Bool, true)
        XCTAssertEqual(installed.result["userConfig"] as? String, rig.world.userSSHConfig.path)
        XCTAssertEqual(installed.result["backup"] as? String, rig.world.userSSHConfigBackup.path)
        let afterInstall = try contents(of: rig.world.userSSHConfig)
        let include = try XCTUnwrap(installed.result["include"] as? String)
        XCTAssertEqual(afterInstall.components(separatedBy: include).count - 1, 1, afterInstall)
        XCTAssertTrue(afterInstall.contains("Host keep-me"), afterInstall)
        XCTAssertTrue(afterInstall.contains("User alice"), afterInstall)
        XCTAssertEqual(try contents(of: rig.world.userSSHConfigBackup), original)
        XCTAssertTrue(FileManager.default.fileExists(atPath: rig.world.sshConfigGenerated.path))

        let again = try await run(harness, ["ssh-config", "--install"])
        XCTAssertEqual(again.exit, 0, again.stdoutText)
        XCTAssertEqual(try contents(of: rig.world.userSSHConfig), afterInstall, "a second install changes nothing")
        XCTAssertEqual(try contents(of: rig.world.userSSHConfigBackup), original, "a second install leaves the backup")
    }

    func testUninstallRemovesTheIncludeAndLeavesTheRestUnchanged() async throws {
        let (rig, harness) = try await started()
        let original = "Host keep-me\n  User alice\n  Port 2222\n"
        try original.write(to: rig.world.userSSHConfig, atomically: true, encoding: .utf8)

        let installed = try await run(harness, ["ssh-config", "--install"])
        XCTAssertEqual(installed.exit, 0, installed.stdoutText)
        let include = try XCTUnwrap(installed.result["include"] as? String)

        let removed = try await run(harness, ["ssh-config", "--uninstall"])
        XCTAssertEqual(removed.exit, 0, removed.stdoutText)
        XCTAssertEqual(removed.result["uninstalled"] as? Bool, true)
        let after = try contents(of: rig.world.userSSHConfig)
        XCTAssertFalse(after.contains(include), after)
        XCTAssertEqual(after, original)

        let again = try await run(harness, ["ssh-config", "--uninstall"])
        XCTAssertEqual(again.exit, 0, again.stdoutText)
        XCTAssertEqual(try contents(of: rig.world.userSSHConfig), original)
    }

    func testUninstallRemovesAUserConfigThatInstallCreated() async throws {
        let (rig, harness) = try await started()
        XCTAssertFalse(FileManager.default.fileExists(atPath: rig.world.userSSHConfig.path))

        let installed = try await run(harness, ["ssh-config", "--install"])
        XCTAssertEqual(installed.exit, 0, installed.stdoutText)
        XCTAssertTrue(FileManager.default.fileExists(atPath: rig.world.userSSHConfig.path))

        let removed = try await run(harness, ["ssh-config", "--uninstall"])
        XCTAssertEqual(removed.exit, 0, removed.stdoutText)
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: rig.world.userSSHConfig.path),
            "uninstall leaves no leftover file when install created the user's SSH configuration"
        )
    }

    func testInstallAndUninstallEditTheFileASymlinkedUserConfigPointsAtAndKeepTheLink() async throws {
        let (rig, harness) = try await started()
        let dotfiles = rig.world.sshFolder.appending(path: "dotfiles")
        try FileManager.default.createDirectory(at: dotfiles, withIntermediateDirectories: true)
        let target = dotfiles.appending(path: "config")
        let original = "Host keep-me\n  User alice\n"
        try original.write(to: target, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o640], ofItemAtPath: target.path)
        try FileManager.default.createSymbolicLink(at: rig.world.userSSHConfig, withDestinationURL: target)
        func mode(of url: URL) throws -> Int {
            try XCTUnwrap(FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int)
        }

        let installed = try await run(harness, ["ssh-config", "--install"])
        XCTAssertEqual(installed.exit, 0, installed.stdoutText)
        let include = try XCTUnwrap(installed.result["include"] as? String)
        XCTAssertEqual(
            try FileManager.default.destinationOfSymbolicLink(atPath: rig.world.userSSHConfig.path), target.path,
            "install keeps the user's SSH configuration a link"
        )
        XCTAssertTrue(try contents(of: target).contains(include), "the include lands in the file the link points at")
        XCTAssertTrue(try contents(of: target).contains("Host keep-me"))
        XCTAssertEqual(try mode(of: target), 0o640, "the file keeps its own permissions, not the link's")

        let removed = try await run(harness, ["ssh-config", "--uninstall"])
        XCTAssertEqual(removed.exit, 0, removed.stdoutText)
        XCTAssertEqual(
            try FileManager.default.destinationOfSymbolicLink(atPath: rig.world.userSSHConfig.path), target.path,
            "uninstall keeps the link too"
        )
        XCTAssertEqual(try contents(of: target), original, "the rest of the file is unchanged")
        XCTAssertEqual(try mode(of: target), 0o640)
    }

    func testUninstallStripsTheIncludeFromAnEmptyFileASymlinkedUserConfigPointsAt() async throws {
        let (rig, harness) = try await started()
        let dotfiles = rig.world.sshFolder.appending(path: "dotfiles")
        try FileManager.default.createDirectory(at: dotfiles, withIntermediateDirectories: true)
        let target = dotfiles.appending(path: "config")
        try Data().write(to: target)
        try FileManager.default.createSymbolicLink(at: rig.world.userSSHConfig, withDestinationURL: target)

        let installed = try await run(harness, ["ssh-config", "--install"])
        XCTAssertEqual(installed.exit, 0, installed.stdoutText)
        let include = try XCTUnwrap(installed.result["include"] as? String)
        XCTAssertTrue(try contents(of: target).contains(include))

        let removed = try await run(harness, ["ssh-config", "--uninstall"])
        XCTAssertEqual(removed.exit, 0, removed.stdoutText)
        XCTAssertEqual(try contents(of: target), "", "the include is gone from the file, and the file stays")
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: rig.world.userSSHConfig.path), target.path)
    }

    func testPasswordsAreNeverWrittenToSSHConfiguration() async throws {
        let (rig, harness) = try await started()
        markRunning(rig, "ci-mac", ip: "192.168.64.21")
        markRunning(rig, "linux-1", ip: "192.168.64.22")
        rig.world.host.specs["linux-1"] = GuestSpec(os: .linux, cpuCount: 2, memoryBytes: 4 << 30)
        rig.world.ssh[.macOS]?.username = Self.plantedUsername
        rig.world.ssh[.macOS]?.password = Self.plantedPassword
        rig.world.ssh[.linux]?.username = "linux-guest"
        rig.world.ssh[.linux]?.password = Self.plantedPassword
        try "Host keep-me\n".write(to: rig.world.userSSHConfig, atomically: true, encoding: .utf8)

        let printed = try await run(harness, ["ssh-config", "--print"])
        let written = try await run(harness, ["ssh-config"])
        let installed = try await run(harness, ["ssh-config", "--install"])
        for reply in [printed, written, installed] {
            XCTAssertEqual(reply.exit, 0, reply.stdoutText)
            assertNoSecret(reply.stdoutText)
            assertNoSecret(reply.stderr)
        }
        let generated = try contents(of: rig.world.sshConfigGenerated)
        let user = try contents(of: rig.world.userSSHConfig)
        assertNoSecret(generated)
        assertNoPasswordWord(generated)
        assertNoSecret(user)
        assertNoPasswordWord(user)
        if FileManager.default.fileExists(atPath: rig.world.userSSHConfigBackup.path) {
            let backup = try contents(of: rig.world.userSSHConfigBackup)
            assertNoSecret(backup)
            assertNoPasswordWord(backup)
        }
        assertNoSecret(rig.logs.text)
        XCTAssertTrue(try contents(of: rig.world.sshConfigGenerated).contains("User linux-guest"))
    }

    func testSchemaDescribesSSHConfigAndRepliesMatch() async throws {
        let (rig, harness) = try await started()
        markRunning(rig, "ci-mac", ip: "192.168.64.21")
        try "Host keep-me\n".write(to: rig.world.userSSHConfig, atomically: true, encoding: .utf8)

        let schemaReply = try await run(harness, ["schema"])
        let commands = try XCTUnwrap(schemaReply.result["commands"] as? [[String: Any]])
        let envelope = try XCTUnwrap(schemaReply.result["envelope"] as? [String: Any])
        let command = try XCTUnwrap(commands.first { ($0["words"] as? [String]) == ["ssh-config"] })
        let flags = (command["flags"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }
        XCTAssertEqual(Set(flags), ["--print", "--install", "--uninstall"])
        XCTAssertEqual(command["writes"] as? Bool, true)
        XCTAssertNotNil(command["resultSchema"] as? [String: Any])
        XCTAssertNotNil(command["errorSchema"] as? [String: Any])

        func check(_ arguments: [String]) async throws {
            let reply = try await run(harness, arguments)
            ControlJSONSchemaCheck.assertValid(reply.json, schema: envelope)
            if reply.ok {
                let schema = try XCTUnwrap(command["resultSchema"] as? [String: Any])
                ControlJSONSchemaCheck.assertValid(try XCTUnwrap(reply.json["result"]), schema: schema)
            } else {
                let schema = try XCTUnwrap(command["errorSchema"] as? [String: Any])
                ControlJSONSchemaCheck.assertValid(try XCTUnwrap(reply.json["error"]), schema: schema)
            }
        }

        try await check(["ssh-config", "--print"])
        try await check(["ssh-config"])
        try await check(["ssh-config", "--install"])
        try await check(["ssh-config", "--uninstall"])
        try await check(["ssh-config", "--print", "--install"])
        try await check(["ssh-config", "--nope"])

        let conflict = try await run(harness, ["ssh-config", "--print", "--install"])
        XCTAssertEqual(conflict.exit, 2, conflict.stdoutText)
        XCTAssertEqual(conflict.code, "usage")
    }

    func testWriteFailureIsStoreFailed() async throws {
        let (rig, harness) = try await started()
        try FileManager.default.createDirectory(at: rig.world.sshConfigGenerated, withIntermediateDirectories: true)

        let schemaReply = try await run(harness, ["schema"])
        let commands = try XCTUnwrap(schemaReply.result["commands"] as? [[String: Any]])
        let command = try XCTUnwrap(commands.first { ($0["words"] as? [String]) == ["ssh-config"] })
        let reply = try await run(harness, ["ssh-config"])
        XCTAssertEqual(reply.exit, 70, reply.stdoutText)
        XCTAssertEqual(reply.code, "storeFailed")
        XCTAssertFalse(reply.ok)
        let schema = try XCTUnwrap(command["errorSchema"] as? [String: Any])
        ControlJSONSchemaCheck.assertValid(try XCTUnwrap(reply.json["error"]), schema: schema)
    }

    func testSSHConfigWithoutTheAppExitsSixtyNine() async throws {
        let binary = try CLIBinaryHarness.requireBinary()
        let missing = "/tmp/tt-ssh-\(UUID().uuidString.prefix(8)).sock"
        let reply = try await CLIBinaryHarness(binary: binary, socketPath: missing).run(["ssh-config", "--print"])
        CLIEnvelope.assertValid(reply)
        XCTAssertEqual(reply.exit, 69)
        XCTAssertEqual(reply.code, "not-running")
    }
}
