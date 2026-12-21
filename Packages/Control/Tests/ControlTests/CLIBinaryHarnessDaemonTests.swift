import ControlProtocol
import Darwin
import Foundation
import XCTest

/// Headless daemon mode, proven through the shipped `tartelet` binary and the real Tartelet process.
@MainActor
final class CLIBinaryHarnessDaemonTests: XCTestCase {
    private static let planted = "daemon-secret-NEVER-PRINT-7c2e"
    private var harness: CLIBinaryHarness?
    private var socketPath = ""
    private var home = ""
    private var isolatedKeychain = ""
    private var previousKeychains: [String] = []
    private var savedDefaults: Data?
    private var menuBar: Process?
    private var daemonPID: pid_t?

    override func setUp() async throws {
        try await super.setUp()
        socketPath = "\(testDirectory.path)/tt-d-\(UUID().uuidString.prefix(8)).sock"
        home = "\(testDirectory.path)/tt-h-\(UUID().uuidString.prefix(8))"
        try FileManager.default.createDirectory(atPath: home, withIntermediateDirectories: true)
        previousKeychains = Self.userKeychains()
        isolatedKeychain = try prepareIsolatedKeychain()
        savedDefaults = Self.exportDefaults()
        Self.deleteDefaults()
        let binary = try CLIBinaryHarness.requireBinary()
        var built = CLIBinaryHarness(binary: binary, socketPath: socketPath, timeout: 60)
        built.extraEnvironment = isolatedEnvironment()
        harness = built
    }

    override func tearDown() async throws {
        if let harness {
            _ = try? await harness.run(["daemon", "stop"])
        }
        stopMenuBar()
        if let daemonPID, daemonPID > 0 {
            kill(daemonPID, SIGTERM)
            kill(daemonPID, SIGKILL)
        }
        unlink(socketPath)
        restoreKeychains()
        restoreDefaults()
        try? FileManager.default.removeItem(atPath: home)
        harness = nil
        try await super.tearDown()
    }

    func testSchemaDescribesDaemonCommandsAndTheAnsweringProcessField() async throws {
        let harness = try requireHarness()
        let reply = try await harness.run(["schema"], socketPath: .some(nil))
        CLIEnvelope.assertValid(reply)
        XCTAssertEqual(reply.exit, 0)

        let commands = try XCTUnwrap(reply.result["commands"] as? [[String: Any]])
        let byName = Dictionary(uniqueKeysWithValues: commands.compactMap { command -> (String, [String: Any])? in
            guard let name = (command["words"] as? [String])?.joined(separator: " ") else {
                return nil
            }
            return (name, command)
        })
        XCTAssertNotNil(byName["daemon start"], "schema lists daemon start")
        XCTAssertNotNil(byName["daemon stop"], "schema lists daemon stop")
        XCTAssertEqual(byName["daemon start"]?["answeredLocally"] as? Bool, true)
        XCTAssertEqual(byName["daemon start"]?["writes"] as? Bool, true)
        XCTAssertEqual(byName["daemon stop"]?["writes"] as? Bool, true)

        let startSchema = try XCTUnwrap(byName["daemon start"]?["resultSchema"] as? [String: Any])
        let startProperties = try XCTUnwrap(startSchema["properties"] as? [String: Any])
        XCTAssertNotNil(startProperties["answeringProcess"])
        XCTAssertNotNil(startProperties["pid"])

        let stopSchema = try XCTUnwrap(byName["daemon stop"]?["resultSchema"] as? [String: Any])
        let stopProperties = try XCTUnwrap(stopSchema["properties"] as? [String: Any])
        XCTAssertNotNil(stopProperties["stopped"])

        let status = try XCTUnwrap(byName["status"]?["resultSchema"] as? [String: Any])
        let statusProperties = try XCTUnwrap(status["properties"] as? [String: Any])
        XCTAssertNotNil(statusProperties["answeringProcess"], "status schema describes answeringProcess")
        XCTAssertTrue((status["required"] as? [String] ?? []).contains("answeringProcess"))
        let answering = try XCTUnwrap(statusProperties["answeringProcess"] as? [String: Any])
        XCTAssertEqual(Set(answering["enum"] as? [String] ?? []), ["daemon", "menuBar"])
    }

    func testDaemonStartServesTheControlSocketAndStatusNamesTheDaemon() async throws {
        let harness = try requireHarness()
        let started = try await run(harness, ["daemon", "start"])
        XCTAssertEqual(started.exit, 0, started.stdoutText)
        XCTAssertEqual(started.result["answeringProcess"] as? String, "daemon")
        let pid = try XCTUnwrap(started.result["pid"] as? Int)
        daemonPID = pid_t(pid)
        XCTAssertGreaterThan(pid, 0)
        XCTAssertEqual(kill(pid_t(pid), 0), 0, "the daemon process is running")
        XCTAssertTrue(commandLine(of: pid_t(pid)).contains("--daemon"), "the daemon runs without the menu-bar UI")

        let status = try await run(harness, ["status"])
        XCTAssertEqual(status.exit, 0, status.stdoutText)
        XCTAssertEqual(status.result["answeringProcess"] as? String, "daemon")
        XCTAssertEqual((status.json["app"] as? [String: Any])?["pid"] as? Int, pid)

        let again = try await run(harness, ["daemon", "start"])
        XCTAssertEqual(again.exit, 1, again.stdoutText)
        XCTAssertEqual(again.code, "alreadyRunning")
        let still = try await run(harness, ["status"])
        XCTAssertEqual(still.exit, 0)
        XCTAssertEqual((still.json["app"] as? [String: Any])?["pid"] as? Int, pid, "the running daemon is left alone")
    }

    func testDaemonAnswersTheSameCLICommandsAsTheMenuBarApp() async throws {
        let harness = try requireHarness()
        try await startDaemon(harness)

        let status = try await run(harness, ["status"])
        XCTAssertEqual(status.exit, 0, status.stdoutText)
        XCTAssertEqual(status.result["answeringProcess"] as? String, "daemon")
        XCTAssertNotNil(status.result["pools"])
        XCTAssertNotNil(status.result["gitHub"])

        let settings = try await run(harness, ["settings", "get"])
        XCTAssertEqual(settings.exit, 0, settings.stdoutText)
        XCTAssertNotNil(settings.result["settings"])

        let saved = try await run(harness, ["settings", "set", "cpuOvercommit", "2"])
        XCTAssertEqual(saved.exit, 0, saved.stdoutText)
        XCTAssertEqual(saved.result["changed"] as? Bool, true)
        let got = try await run(harness, ["settings", "get", "cpuOvercommit"])
        XCTAssertEqual((got.result["settings"] as? [String: Any])?["cpuOvercommit"] as? Int, 2)

        let dry = try await run(harness, ["settings", "set", "cpuOvercommit", "3", "--dry-run"])
        XCTAssertEqual(dry.exit, 0, dry.stdoutText)
        XCTAssertEqual(dry.result["dryRun"] as? Bool, true)
        let unchanged = try await run(harness, ["settings", "get", "cpuOvercommit"])
        XCTAssertEqual((unchanged.result["settings"] as? [String: Any])?["cpuOvercommit"] as? Int, 2)

        let auth = try await run(harness, ["auth", "status"])
        XCTAssertEqual(auth.exit, 0, auth.stdoutText)
        XCTAssertNotNil(auth.result["credentials"])

        let set = try await harness.run(
            ["auth", "set", "linux.sshUsername", "--stdin"], stdin: Data((Self.planted + "\n").utf8)
        )
        CLIEnvelope.assertValid(set)
        XCTAssertEqual(set.exit, 0, set.stdoutText)
        XCTAssertFalse(set.stdoutText.contains(Self.planted))
        let authAfter = try await run(harness, ["auth", "status"])
        XCTAssertEqual(
            (authAfter.result["credentials"] as? [String: [String: Any]])?["linux.sshUsername"]?["state"] as? String,
            "set"
        )
        XCTAssertFalse(authAfter.stdoutText.contains(Self.planted))

        let cleared = try await run(harness, ["auth", "clear", "linux.sshUsername"])
        XCTAssertEqual(cleared.exit, 0, cleared.stdoutText)
        XCTAssertEqual(cleared.result["state"] as? String, "unset")

        let counts = try await run(harness, ["settings", "set", "macOS.count", "0", "linux.count", "0"])
        XCTAssertEqual(counts.exit, 0, counts.stdoutText)

        let poolStart = try await run(harness, ["pool", "start"])
        XCTAssertEqual(poolStart.exit, 1, poolStart.stdoutText)
        XCTAssertEqual(poolStart.code, "notReady")

        let drained = try await run(harness, ["pool", "drain"])
        XCTAssertEqual(drained.exit, 0, drained.stdoutText)
        XCTAssertEqual(drained.result["state"] as? String, "stopped")

        let stopped = try await run(harness, ["pool", "stop"])
        XCTAssertEqual(stopped.exit, 0, stopped.stdoutText)
        XCTAssertEqual(stopped.result["state"] as? String, "stopped")

        let drainWait = try await run(harness, ["pool", "drain", "--wait", "2"])
        XCTAssertEqual(drainWait.exit, 0, drainWait.stdoutText)

        let slots = try await run(harness, ["slots"])
        XCTAssertEqual(slots.exit, 0, slots.stdoutText)
        XCTAssertNotNil(slots.result["state"])

        let roles = try await run(harness, ["slots", "roles"])
        XCTAssertEqual(roles.exit, 0, roles.stdoutText)

        let analytics = try await run(harness, ["analytics", "host"])
        XCTAssertEqual(analytics.exit, 0, analytics.stdoutText)
        XCTAssertNotNil(analytics.result["host"])

        let tasks = try await run(harness, ["tasks"])
        XCTAssertEqual(tasks.exit, 0, tasks.stdoutText)
        XCTAssertNotNil(tasks.result["operations"])
    }

    func testDaemonStopEndsTheDaemonAndLaterCommandsExit69() async throws {
        let harness = try requireHarness()
        try await startDaemon(harness)

        let stopped = try await run(harness, ["daemon", "stop"])
        XCTAssertEqual(stopped.exit, 0, stopped.stdoutText)
        XCTAssertEqual(stopped.result["stopped"] as? Bool, true)
        daemonPID = nil

        try await waitUntilGone(harness)
        for arguments in [["status"], ["settings", "get"], ["auth", "status"], ["pool", "stop"], ["slots"], ["daemon", "stop"]] {
            let reply = try await harness.run(arguments)
            CLIEnvelope.assertValid(reply)
            XCTAssertEqual(reply.exit, 69, arguments.joined(separator: " "))
            XCTAssertEqual(reply.code, "not-running", arguments.joined(separator: " "))
        }

        try await startDaemon(harness)
        let status = try await run(harness, ["status"])
        XCTAssertEqual(status.exit, 0, "the next start succeeds after a clean stop")
    }

    func testDaemonShutsDownOnSIGTERMAndSIGINTAndReleasesTheSocket() async throws {
        let harness = try requireHarness()
        try await startDaemon(harness)
        let pid = try XCTUnwrap(daemonPID)
        XCTAssertEqual(kill(pid, SIGTERM), 0)
        try await waitUntilGone(harness)
        XCTAssertEqual(access(socketPath, F_OK), -1, "SIGTERM removes the socket")
        daemonPID = nil

        try await startDaemon(harness)
        let again = try XCTUnwrap(daemonPID)
        XCTAssertEqual(kill(again, SIGINT), 0)
        try await waitUntilGone(harness)
        XCTAssertEqual(access(socketPath, F_OK), -1, "SIGINT removes the socket")
        daemonPID = nil

        try await startDaemon(harness)
        let status = try await run(harness, ["status"])
        XCTAssertEqual(status.exit, 0, "the next start succeeds after a signal")
    }

    func testTheMenuBarAppAndTheDaemonRefuseToShareTheControlSocket() async throws {
        let harness = try requireHarness()
        try await startDaemon(harness)
        let daemon = try XCTUnwrap(daemonPID)

        let launched = try launchMenuBar()
        XCTAssertNotEqual(launched.terminationStatus, 0, "the menu-bar app refuses to start while the daemon owns the socket")
        XCTAssertTrue(
            launched.stderr.contains("already") || launched.stderr.lowercased().contains("daemon")
                || launched.stderr.contains("control socket"),
            "the refusal is a clear error: \(launched.stderr)"
        )
        let stillDaemon = try await run(harness, ["status"])
        XCTAssertEqual(stillDaemon.exit, 0)
        XCTAssertEqual(stillDaemon.result["answeringProcess"] as? String, "daemon")
        XCTAssertEqual((stillDaemon.json["app"] as? [String: Any])?["pid"] as? Int, Int(daemon))

        let stopped = try await run(harness, ["daemon", "stop"])
        XCTAssertEqual(stopped.exit, 0, stopped.stdoutText)
        daemonPID = nil
        try await waitUntilGone(harness)

        try startMenuBarAndWait()
        let menuStatus = try await waitForStatus(harness)
        XCTAssertEqual(menuStatus.result["answeringProcess"] as? String, "menuBar")
        let menuPID = try XCTUnwrap((menuStatus.json["app"] as? [String: Any])?["pid"] as? Int)

        let refused = try await run(harness, ["daemon", "start"])
        XCTAssertEqual(refused.exit, 1, refused.stdoutText)
        XCTAssertEqual(refused.code, "alreadyRunning")
        XCTAssertTrue(
            (refused.error?["message"] as? String ?? "").localizedCaseInsensitiveContains("menu")
                || (refused.error?["message"] as? String ?? "").localizedCaseInsensitiveContains("already"),
            refused.stdoutText
        )
        let stillMenu = try await run(harness, ["status"])
        XCTAssertEqual(stillMenu.exit, 0)
        XCTAssertEqual(stillMenu.result["answeringProcess"] as? String, "menuBar")
        XCTAssertEqual((stillMenu.json["app"] as? [String: Any])?["pid"] as? Int, menuPID, "the menu-bar app is left alone")

        let stopMenu = try await run(harness, ["daemon", "stop"])
        XCTAssertEqual(stopMenu.exit, 1, stopMenu.stdoutText)
        XCTAssertEqual(stopMenu.code, "notDaemon")
        let afterStop = try await run(harness, ["status"])
        XCTAssertEqual(afterStop.exit, 0, "daemon stop does not quit the menu-bar app")
    }

    func testSettingsAndCredentialsPersistAcrossDaemonRestartsAndAreSharedWithTheMenuBarApp() async throws {
        let harness = try requireHarness()
        try await startDaemon(harness)

        let saved = try await run(harness, ["settings", "set", "cpuOvercommit", "4", "linux.runnerLabels", "daemon-linux"])
        XCTAssertEqual(saved.exit, 0, saved.stdoutText)
        let set = try await harness.run(
            ["auth", "set", "linux.sshPassword", "--stdin"], stdin: Data((Self.planted + "\n").utf8)
        )
        CLIEnvelope.assertValid(set)
        XCTAssertEqual(set.exit, 0, set.stdoutText)
        try await storeAppKey(harness)

        let stopped = try await run(harness, ["daemon", "stop"])
        XCTAssertEqual(stopped.exit, 0, stopped.stdoutText)
        daemonPID = nil
        try await waitUntilGone(harness)

        try await startDaemon(harness)
        let settings = try await run(harness, ["settings", "get", "cpuOvercommit"])
        XCTAssertEqual((settings.result["settings"] as? [String: Any])?["cpuOvercommit"] as? Int, 4)
        let labels = try await run(harness, ["settings", "get", "linux.runnerLabels"])
        XCTAssertEqual((labels.result["settings"] as? [String: Any])?["linux.runnerLabels"] as? String, "daemon-linux")
        let auth = try await run(harness, ["auth", "status"])
        XCTAssertEqual(
            (auth.result["credentials"] as? [String: [String: Any]])?["linux.sshPassword"]?["state"] as? String,
            "set"
        )
        XCTAssertFalse(auth.stdoutText.contains(Self.planted))
        expectAppKey(in: auth, "after a daemon restart")

        let halt = try await run(harness, ["daemon", "stop"])
        XCTAssertEqual(halt.exit, 0, halt.stdoutText)
        daemonPID = nil
        try await waitUntilGone(harness)

        try startMenuBarAndWait()
        let menuSettings = try await waitForStatus(harness)
        XCTAssertEqual(menuSettings.result["answeringProcess"] as? String, "menuBar")
        let fromMenu = try await run(harness, ["settings", "get", "cpuOvercommit"])
        XCTAssertEqual((fromMenu.result["settings"] as? [String: Any])?["cpuOvercommit"] as? Int, 4)
        let menuAuth = try await run(harness, ["auth", "status"])
        XCTAssertEqual(
            (menuAuth.result["credentials"] as? [String: [String: Any]])?["linux.sshPassword"]?["state"] as? String,
            "set"
        )
        XCTAssertFalse(menuAuth.stdoutText.contains(Self.planted))
        expectAppKey(in: menuAuth, "in the menu-bar app")

        _ = try await run(harness, ["auth", "clear", "linux.sshPassword"])
        try await clearAppKey(harness)
    }

    func testTheAppKeyTakesEveryFormTheSignerAcceptsAndKeepsTheOldKeyWhenOneIsRefused() async throws {
        let harness = try requireHarness()
        try await startDaemon(harness)
        try await storeAppKey(harness)

        let refused = try await harness.run(
            ["auth", "set", "gitHub.privateKey", "--stdin"], stdin: PrivateKeyFixture.crlf(PrivateKeyFixture.pem())
        )
        CLIEnvelope.assertValid(refused)
        XCTAssertEqual(refused.exit, 2, refused.stdoutText)
        XCTAssertEqual(refused.code, "invalidValue")
        expectAppKey(in: try await run(harness, ["auth", "status"]), "after a key the signer refuses")

        let pkcs8 = try await harness.run(["auth", "set", "gitHub.privateKey", "--stdin"], stdin: PrivateKeyFixture.pkcs8PEM())
        CLIEnvelope.assertValid(pkcs8)
        XCTAssertEqual(pkcs8.exit, 0, "a BEGIN PRIVATE KEY key is stored: \(pkcs8.stdoutText)")
        expectAppKey(in: try await run(harness, ["auth", "status"]), "after a BEGIN PRIVATE KEY key")

        try await clearAppKey(harness)
    }

    func testDaemonRepliesMatchTheSchemasTheHelperReports() async throws {
        let harness = try requireHarness()
        let schemaReply = try await harness.run(["schema"], socketPath: .some(nil))
        CLIEnvelope.assertValid(schemaReply)
        let commands = try XCTUnwrap(schemaReply.result["commands"] as? [[String: Any]])
        let envelope = try XCTUnwrap(schemaReply.result["envelope"] as? [String: Any])
        let byName = Dictionary(uniqueKeysWithValues: commands.compactMap { command -> (String, [String: Any])? in
            guard let name = (command["words"] as? [String])?.joined(separator: " ") else {
                return nil
            }
            return (name, command)
        })

        func check(_ reply: CLIBinaryHarness.Reply, command name: String) throws {
            CLIEnvelope.assertValid(reply)
            ControlJSONSchemaCheck.assertValid(reply.json, schema: envelope)
            let command = try XCTUnwrap(byName[name], name)
            if reply.ok {
                let schema = try XCTUnwrap(command["resultSchema"] as? [String: Any], name)
                ControlJSONSchemaCheck.assertValid(try XCTUnwrap(reply.json["result"]), schema: schema)
            } else {
                let schema = try XCTUnwrap(command["errorSchema"] as? [String: Any], name)
                ControlJSONSchemaCheck.assertValid(try XCTUnwrap(reply.json["error"]), schema: schema)
            }
        }

        let missing = try await harness.run(["daemon", "stop"])
        try check(missing, command: "daemon stop")
        XCTAssertEqual(missing.exit, 69)

        let started = try await harness.run(["daemon", "start"])
        try check(started, command: "daemon start")
        XCTAssertEqual(started.exit, 0, started.stdoutText)
        daemonPID = (started.result["pid"] as? Int).map(pid_t.init)

        try check(try await harness.run(["status"]), command: "status")
        try check(try await harness.run(["settings", "get"]), command: "settings get")
        try check(try await harness.run(["settings", "set", "cpuOvercommit", "2"]), command: "settings set")
        try check(try await harness.run(["auth", "status"]), command: "auth status")
        try check(try await harness.run(["pool", "stop"]), command: "pool stop")
        try check(try await harness.run(["slots"]), command: "slots")
        try check(try await harness.run(["daemon", "start"]), command: "daemon start")

        let usage = try await harness.run(["daemon", "start", "--nope"])
        try check(usage, command: "daemon start")
        XCTAssertEqual(usage.exit, 2)

        let stopped = try await harness.run(["daemon", "stop"])
        try check(stopped, command: "daemon stop")
        daemonPID = nil
    }
}

private extension CLIBinaryHarnessDaemonTests {
    func isolatedEnvironment() -> [String: String] {
        [
            "CFFIXED_USER_HOME": home,
            "HOME": home,
            "TARTELET_CONTROL_TIMEOUT": "5",
            ControlSocket.environmentKey: socketPath
        ]
    }

    /// Isolated `HOME` has no login keychain, so a Keychain write would wait on a prompt the daemon cannot show.
    func prepareIsolatedKeychain() throws -> String {
        let directory = (home as NSString).appendingPathComponent("Library/Keychains")
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        let path = (directory as NSString).appendingPathComponent("login.keychain-db")
        let created = Self.security(["create-keychain", "-p", "tartelet-test", path])
        XCTAssertEqual(created.status, 0, "isolated login keychain: \(created.stderr)")
        _ = Self.security(["set-keychain-settings", path])
        _ = Self.security(["unlock-keychain", "-p", "tartelet-test", path])
        return path
    }

    func restoreKeychains() {
        if !isolatedKeychain.isEmpty {
            _ = Self.security(["delete-keychain", isolatedKeychain])
            isolatedKeychain = ""
        }
        if !previousKeychains.isEmpty {
            _ = Self.security(["list-keychains", "-d", "user", "-s"] + previousKeychains)
            previousKeychains = []
        }
    }

    static func userKeychains() -> [String] {
        security(["list-keychains", "-d", "user"]).stdout
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "\"")) }
            .filter { !$0.isEmpty }
    }

    static func security(_ arguments: [String]) -> (status: Int32, stdout: String, stderr: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        process.arguments = arguments
        let stdout = Pipe()
        let stderr = Pipe()
        process.standardOutput = stdout
        process.standardError = stderr
        process.standardInput = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return (1, "", error.localizedDescription)
        }
        process.waitUntilExit()
        return (
            process.terminationStatus,
            String(bytes: stdout.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? "",
            String(bytes: stderr.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        )
    }

    /// `cfprefsd` keys Tartelet's settings by the login user, so isolated `HOME` does not hide them.
    static let defaultsDomain = "dk.shape.Tartelet"

    static func exportDefaults() -> Data? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/defaults")
        process.arguments = ["export", defaultsDomain, "-"]
        let stdout = Pipe()
        process.standardOutput = stdout
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        try? process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            return nil
        }
        return stdout.fileHandleForReading.readDataToEndOfFile()
    }

    static func deleteDefaults() {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/defaults")
        process.arguments = ["delete", defaultsDomain]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        try? process.run()
        process.waitUntilExit()
    }

    func restoreDefaults() {
        Self.deleteDefaults()
        guard let savedDefaults, !savedDefaults.isEmpty else {
            self.savedDefaults = nil
            return
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/defaults")
        process.arguments = ["import", Self.defaultsDomain, "-"]
        let stdin = Pipe()
        process.standardInput = stdin
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try? process.run()
        stdin.fileHandleForWriting.write(savedDefaults)
        try? stdin.fileHandleForWriting.close()
        process.waitUntilExit()
        self.savedDefaults = nil
    }

    /// An app signed without keychain entitlements, as CI builds it, must keep the GitHub App key.
    func storeAppKey(_ harness: CLIBinaryHarness) async throws {
        let set = try await harness.run(["auth", "set", "gitHub.privateKey", "--stdin"], stdin: PrivateKeyFixture.pem())
        CLIEnvelope.assertValid(set)
        XCTAssertEqual(set.exit, 0, set.stdoutText)
        XCTAssertFalse(set.stdoutText.contains("PRIVATE KEY"))
        expectAppKey(in: try await run(harness, ["auth", "status"]), "right after it was stored")
    }

    func expectAppKey(in status: CLIBinaryHarness.Reply, _ when: String, file: StaticString = #filePath, line: UInt = #line) {
        let key = (status.result["credentials"] as? [String: [String: Any]])?["gitHub.privateKey"]
        XCTAssertEqual(key?["state"] as? String, "set", "the App key is set \(when)", file: file, line: line)
        XCTAssertEqual(key?["works"] as? Bool, true, "the App key signs the App JWT \(when)", file: file, line: line)
        XCTAssertFalse(status.stdoutText.contains("PRIVATE KEY"), file: file, line: line)
    }

    func clearAppKey(_ harness: CLIBinaryHarness) async throws {
        let cleared = try await run(harness, ["auth", "clear", "gitHub.privateKey"])
        XCTAssertEqual(cleared.exit, 0, cleared.stdoutText)
        let status = try await run(harness, ["auth", "status"])
        let key = (status.result["credentials"] as? [String: [String: Any]])?["gitHub.privateKey"]
        XCTAssertEqual(key?["state"] as? String, "unset")
    }

    func requireHarness() throws -> CLIBinaryHarness {
        try XCTUnwrap(harness)
    }

    func run(
        _ harness: CLIBinaryHarness, _ arguments: [String], file: StaticString = #filePath, line: UInt = #line
    ) async throws -> CLIBinaryHarness.Reply {
        let reply = try await harness.run(arguments)
        CLIEnvelope.assertValid(reply, file: file, line: line)
        return reply
    }

    func startDaemon(_ harness: CLIBinaryHarness) async throws {
        let started = try await run(harness, ["daemon", "start"])
        XCTAssertEqual(started.exit, 0, started.stdoutText)
        daemonPID = (started.result["pid"] as? Int).map(pid_t.init)
    }

    func waitUntilGone(_ harness: CLIBinaryHarness) async throws {
        let deadline = Date().addingTimeInterval(15)
        while Date() < deadline {
            let reply = try await harness.run(["status"])
            if reply.exit == 69 {
                return
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTFail("the daemon was still answering after shutdown")
    }

    func waitForStatus(_ harness: CLIBinaryHarness) async throws -> CLIBinaryHarness.Reply {
        let deadline = Date().addingTimeInterval(20)
        while Date() < deadline {
            let reply = try await harness.run(["status"])
            if reply.exit == 0 {
                CLIEnvelope.assertValid(reply)
                return reply
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTFail("the menu-bar app did not answer status")
        return try await harness.run(["status"])
    }

    func appBinary() throws -> URL {
        let helper = try CLIBinaryHarness.requireBinary()
        let app = helper.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let binary = app.appending(path: "Contents/MacOS/Tartelet")
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: binary.path), binary.path)
        return binary
    }

    func launchMenuBar() throws -> (terminationStatus: Int32, stderr: String) {
        let process = Process()
        process.executableURL = try appBinary()
        var env = ProcessInfo.processInfo.environment
        isolatedEnvironment().forEach { env[$0.key] = $0.value }
        process.environment = env
        let stderr = Pipe()
        process.standardOutput = FileHandle.nullDevice
        process.standardError = stderr
        process.standardInput = FileHandle.nullDevice
        try process.run()
        let deadline = Date().addingTimeInterval(15)
        while process.isRunning, Date() < deadline {
            Thread.sleep(forTimeInterval: 0.05)
        }
        if process.isRunning {
            process.terminate()
            waitUntilExitOrKill(process)
            XCTFail("the menu-bar app stayed running instead of refusing the occupied socket")
        } else {
            process.waitUntilExit()
        }
        let text = String(bytes: stderr.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        return (process.terminationStatus, text)
    }

    func startMenuBarAndWait() throws {
        let process = Process()
        process.executableURL = try appBinary()
        var env = ProcessInfo.processInfo.environment
        isolatedEnvironment().forEach { env[$0.key] = $0.value }
        process.environment = env
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        try process.run()
        menuBar = process
    }

    func stopMenuBar() {
        guard let menuBar else {
            return
        }
        if menuBar.isRunning {
            menuBar.terminate()
            waitUntilExitOrKill(menuBar)
        }
        self.menuBar = nil
    }

    func waitUntilExitOrKill(_ process: Process) {
        let deadline = Date().addingTimeInterval(5)
        while process.isRunning, Date() < deadline {
            Thread.sleep(forTimeInterval: 0.05)
        }
        if process.isRunning {
            kill(process.processIdentifier, SIGKILL)
        }
        process.waitUntilExit()
    }

    func commandLine(of pid: pid_t) -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/ps")
        process.arguments = ["-p", String(pid), "-o", "args="]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        try? process.run()
        process.waitUntilExit()
        return String(bytes: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
    }
}
