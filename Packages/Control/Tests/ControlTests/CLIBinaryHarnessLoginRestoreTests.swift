import ControlProtocol
import Darwin
import Foundation
import XCTest

/// Launch at login, pool restore and slots-plan restore, through the shipped `tartelet` binary.
@MainActor
final class CLIBinaryHarnessLoginRestoreTests: XCTestCase {
    private var rig: SlotRig?
    private var harness: CLIBinaryHarness?
    private var socketPath = ""
    private var home = ""
    private var isolatedKeychain = ""
    private var previousKeychains: [String] = []
    private var savedDefaults: Data?
    private var menuBar: Process?
    private var daemonPID: pid_t?

    override func tearDown() async throws {
        if let harness, !socketPath.isEmpty {
            _ = try? await harness.run(["daemon", "stop"])
        }
        stopMenuBar()
        if let daemonPID, daemonPID > 0 {
            kill(daemonPID, SIGTERM)
            kill(daemonPID, SIGKILL)
        }
        if !socketPath.isEmpty {
            unlink(socketPath)
        }
        restoreKeychains()
        restoreDefaults()
        if !home.isEmpty {
            try? FileManager.default.removeItem(atPath: home)
        }
        rig?.world.stopPools()
        rig?.stopServer()
        rig = nil
        harness = nil
        try await super.tearDown()
    }

    func testLaunchAtLoginSettingIsReadableWritableAndDryRunSavesNothing() async throws {
        let (rig, harness) = try await startedRig()

        let initial = try await run(harness, ["settings", "get", "launchAtLogin"])
        XCTAssertEqual(initial.exit, 0, initial.stdoutText)
        XCTAssertEqual((initial.result["settings"] as? [String: Any])?["launchAtLogin"] as? Bool, false)

        let dry = try await run(harness, ["settings", "set", "launchAtLogin", "true", "--dry-run"])
        XCTAssertEqual(dry.exit, 0, dry.stdoutText)
        XCTAssertEqual(dry.result["dryRun"] as? Bool, true)
        XCTAssertEqual(dry.result["changed"] as? Bool, true)
        let diff = try XCTUnwrap(dry.result["diff"] as? [[String: Any]])
        XCTAssertEqual(diff.count, 1)
        XCTAssertEqual(diff[0]["key"] as? String, "launchAtLogin")
        XCTAssertEqual(diff[0]["old"] as? Bool, false)
        XCTAssertEqual(diff[0]["new"] as? Bool, true)
        XCTAssertFalse(rig.world.settings.launchAtLogin, "dry-run saved nothing")

        let saved = try await run(harness, ["settings", "set", "launchAtLogin", "true"])
        XCTAssertEqual(saved.exit, 0, saved.stdoutText)
        XCTAssertEqual((saved.result["settings"] as? [String: Any])?["launchAtLogin"] as? Bool, true)
        XCTAssertTrue(rig.world.settings.launchAtLogin)

        let got = try await run(harness, ["settings", "get", "launchAtLogin"])
        XCTAssertEqual((got.result["settings"] as? [String: Any])?["launchAtLogin"] as? Bool, true)

        let invalid = try await run(harness, ["settings", "set", "launchAtLogin", "yes"])
        XCTAssertEqual(invalid.exit, 2)
        XCTAssertEqual(invalid.code, "invalidValue")
        XCTAssertTrue(rig.world.settings.launchAtLogin)

        let off = try await run(harness, ["settings", "set", "launchAtLogin", "false"])
        XCTAssertEqual(off.exit, 0, off.stdoutText)
        XCTAssertFalse(rig.world.settings.launchAtLogin)
    }

    func testSchemaDescribesLaunchAtLoginAndRestoreStatusFields() async throws {
        let (_, harness) = try await startedRig()
        let schema = try await run(harness, ["schema"])
        let commands = try XCTUnwrap(schema.result["commands"] as? [[String: Any]])
        let envelope = try XCTUnwrap(schema.result["envelope"] as? [String: Any])
        let byName = Dictionary(uniqueKeysWithValues: commands.compactMap { command -> (String, [String: Any])? in
            guard let name = (command["words"] as? [String])?.joined(separator: " ") else {
                return nil
            }
            return (name, command)
        })

        let statusSchema = try XCTUnwrap(byName["status"]?["resultSchema"] as? [String: Any])
        let statusProperties = try XCTUnwrap(statusSchema["properties"] as? [String: Any])
        for field in ["launchAtLogin", "restoredPools", "restoredPlan"] {
            XCTAssertNotNil(statusProperties[field], "status schema describes \(field)")
            XCTAssertTrue((statusSchema["required"] as? [String] ?? []).contains(field), "status requires \(field)")
        }
        XCTAssertNotNil(statusProperties["restoreBlocked"], "status schema describes restoreBlocked")

        let details = (byName["settings get"]?["details"] as? String ?? "")
            + (byName["settings set"]?["details"] as? String ?? "")
            + (byName["status"]?["details"] as? String ?? "")
        XCTAssertTrue(details.contains("launchAtLogin"), "schema documents the launchAtLogin setting")

        func check(_ arguments: [String], command name: String) async throws {
            let reply = try await run(harness, arguments)
            ControlJSONSchemaCheck.assertValid(reply.json, schema: envelope)
            let command = try XCTUnwrap(byName[name], name)
            if reply.ok {
                let resultSchema = try XCTUnwrap(command["resultSchema"] as? [String: Any], name)
                ControlJSONSchemaCheck.assertValid(try XCTUnwrap(reply.json["result"]), schema: resultSchema)
            } else {
                let errorSchema = try XCTUnwrap(command["errorSchema"] as? [String: Any], name)
                ControlJSONSchemaCheck.assertValid(try XCTUnwrap(reply.json["error"]), schema: errorSchema)
            }
        }

        try await check(["settings", "get", "launchAtLogin"], command: "settings get")
        try await check(["settings", "set", "launchAtLogin", "true", "--dry-run"], command: "settings set")
        try await check(["settings", "set", "launchAtLogin", "maybe"], command: "settings set")
        try await check(["status"], command: "status")
        try await check(["settings", "set", "launchAtLogin", "true"], command: "settings set")
        try await check(["status"], command: "status")
    }

    func testANormalStartDoesNotRestorePoolsOrThePlan() async throws {
        let (_, harness) = try await startedRig()
        let status = try await run(harness, ["status"])
        XCTAssertEqual(status.exit, 0, status.stdoutText)
        XCTAssertEqual(status.result["launchAtLogin"] as? Bool, false)
        XCTAssertEqual(status.result["restoredPools"] as? Bool, false)
        XCTAssertEqual(status.result["restoredPlan"] as? Bool, false)
        XCTAssertEqual((status.result["restoreBlocked"] as? [[String: Any]])?.count ?? 0, 0)
    }

    func testLoginRestoreStartsPoolsThatWereRunningAndLeavesStoppedPoolsStopped() async throws {
        let (rig, harness) = try await startedRig()
        rig.world.settings[pool: .linux, \.numberOfVirtualMachines] = 0

        let started = try await run(harness, ["pool", "start"])
        XCTAssertEqual(started.exit, 0, started.stdoutText)
        try await waitUntil { rig.world.pools.fleet(.macOS).isStarted }
        XCTAssertFalse(rig.world.pools.fleet(.linux).isStarted)

        try await restartAtLogin(rig)
        try await waitUntil { rig.world.pools.fleet(.macOS).isStarted }

        let status = try await run(harness, ["status"])
        XCTAssertEqual(status.exit, 0, status.stdoutText)
        XCTAssertEqual(status.result["restoredPools"] as? Bool, true)
        XCTAssertEqual(status.result["restoredPlan"] as? Bool, true)
        let pools = try XCTUnwrap(status.result["pools"] as? [String: [String: Any]])
        XCTAssertEqual(pools["macOS"]?["started"] as? Bool, true, "a pool that was running is started again")
        XCTAssertEqual(pools["linux"]?["started"] as? Bool, false, "a pool that was stopped stays stopped")

        let stopped = try await run(harness, ["pool", "stop"])
        XCTAssertEqual(stopped.exit, 0, stopped.stdoutText)
        try await waitUntil { !rig.world.pools.isAnyStarted }

        try await restartAtLogin(rig)
        let afterStop = try await run(harness, ["status"])
        XCTAssertEqual(afterStop.result["restoredPools"] as? Bool, true)
        let stoppedPools = try XCTUnwrap(afterStop.result["pools"] as? [String: [String: Any]])
        XCTAssertEqual(stoppedPools["macOS"]?["started"] as? Bool, false)
        XCTAssertEqual(stoppedPools["linux"]?["started"] as? Bool, false)
        XCTAssertFalse(rig.world.pools.isAnyStarted)
    }

    func testLoginRestoreKeepsTheSavedSlotsPlanAndGeneration() async throws {
        let (rig, harness) = try await startedRig()
        try await prepareSlots(harness, rig)

        let before = try await run(harness, ["slots"])
        XCTAssertEqual(before.exit, 0, before.stdoutText)
        let generation = try XCTUnwrap((before.result["plan"] as? [String: Any])?["generation"] as? Int)
        XCTAssertGreaterThan(generation, 0)
        let split = try XCTUnwrap(before.result["plan"] as? [String: Any])

        try await restartAtLogin(rig)
        await rig.world.slots.tick()

        let status = try await run(harness, ["status"])
        XCTAssertEqual(status.result["restoredPlan"] as? Bool, true)

        let after = try await run(harness, ["slots"])
        XCTAssertEqual(after.exit, 0, after.stdoutText)
        let plan = try XCTUnwrap(after.result["plan"] as? [String: Any])
        XCTAssertEqual(plan["generation"] as? Int, generation, "the saved generation survives the restart")
        XCTAssertEqual(plan["pool"] as? Int, split["pool"] as? Int)
        XCTAssertEqual(plan["vms"] as? [String], split["vms"] as? [String])
        let state = try XCTUnwrap(after.result["state"] as? String)
        XCTAssertTrue(["pending", "settled", "blocked"].contains(state), "carry-out uses the usual states, got \(state)")
    }

    func testLoginRestoreBlocksPoolsAndRolesThatDoNotFitCapacityOrSeats() async throws {
        let (rig, harness) = try await startedRig()
        let started = try await run(harness, ["pool", "start"])
        XCTAssertEqual(started.exit, 0, started.stdoutText)
        try await waitUntil { rig.world.pools.isAnyStarted }

        rig.world.capacityHost.memoryPressure = .critical
        try await restartAtLogin(rig)

        let status = try await run(harness, ["status"])
        XCTAssertEqual(status.result["restoredPools"] as? Bool, true)
        XCTAssertFalse(rig.world.pools.isAnyStarted, "capacity refuses a restore the host cannot take")
        let blocked = try XCTUnwrap(status.result["restoreBlocked"] as? [[String: Any]])
        XCTAssertFalse(blocked.isEmpty, "a restore that does not fit is reported as blocked")
        XCTAssertTrue(
            blocked.contains { !(($0["reasons"] as? [String]) ?? []).isEmpty },
            "blocked restore names its reasons: \(blocked)"
        )

        rig.world.capacityHost.memoryPressure = .normal
        rig.world.settings[pool: .macOS, \.numberOfVirtualMachines] = 2
        for arguments in [
            ["slots", "role", "add", "qa-1", "--macos"],
            ["slots", "set", "--pool", "0", "--vm", "qa-1"]
        ] {
            let reply = try await run(harness, arguments)
            XCTAssertEqual(reply.exit, 0, arguments.joined(separator: " ") + " " + reply.stdoutText)
        }
        let restarted = try await run(harness, ["pool", "start"])
        XCTAssertEqual(restarted.exit, 0, restarted.stdoutText)
        try await waitUntil { rig.world.pools.fleet(.macOS).isStarted }

        try await restartAtLogin(rig)
        try await waitUntil { rig.world.pools.fleet(.macOS).isStarted }
        await rig.world.slots.tick()

        let slots = try await run(harness, ["slots"])
        XCTAssertEqual(slots.result["state"] as? String, "blocked")
        let reasons = (slots.result["blocked"] as? [[String: Any]] ?? []).compactMap { $0["message"] as? String }
        XCTAssertFalse(reasons.isEmpty, "a plan that no longer fits the seats is blocked with its reasons")
        let ownSeats = rig.world.pools.fleet(.macOS).isStarted
            ? rig.world.settings[pool: .macOS, \.numberOfVirtualMachines] : 0
        XCTAssertLessThanOrEqual(rig.hostMacOSGuests + ownSeats, 2)
        XCTAssertFalse(rig.qa.status.hasPrefix("running"), "a role VM does not start when the restored pool holds the seats")
    }

    func testLaunchAtLoginStartsTheDaemonWithoutTheMenuBarAndRestoresThePlan() async throws {
        let harness = try startedDaemonHarness()
        try await startDaemon(harness)

        let enabled = try await run(harness, ["settings", "set", "launchAtLogin", "true"])
        XCTAssertEqual(enabled.exit, 0, enabled.stdoutText)
        let plist = launchAgentPlist()
        XCTAssertTrue(FileManager.default.fileExists(atPath: plist), "launch at login writes the daemon LaunchAgent")
        let data = try Data(contentsOf: URL(fileURLWithPath: plist))
        let agent = try XCTUnwrap(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        let arguments = try XCTUnwrap(agent["ProgramArguments"] as? [String])
        XCTAssertEqual(Array(arguments.dropFirst()), ["--daemon", "--login"])
        let exitTimeout = try XCTUnwrap(agent["ExitTimeOut"] as? Int, "the login agent needs an explicit exit timeout")
        XCTAssertGreaterThan(exitTimeout, 30, "allow the full pool drain and time to flush telemetry")

        let dryOff = try await run(harness, ["settings", "set", "launchAtLogin", "false", "--dry-run"])
        XCTAssertEqual(dryOff.exit, 0, dryOff.stdoutText)
        XCTAssertTrue(FileManager.default.fileExists(atPath: plist), "dry-run leaves the LaunchAgent in place")

        let plan = try await run(harness, ["slots", "set", "--pool", "2"])
        XCTAssertEqual(plan.exit, 0, plan.stdoutText)
        let generation = try XCTUnwrap((plan.result["plan"] as? [String: Any])?["generation"] as? Int)

        let stopped = try await run(harness, ["daemon", "stop"])
        XCTAssertEqual(stopped.exit, 0, stopped.stdoutText)
        daemonPID = nil
        try await waitUntilGone(harness)

        try startLoginDaemon()
        let status = try await waitForLoginRestore(harness)
        XCTAssertEqual(status.result["answeringProcess"] as? String, "daemon")
        XCTAssertEqual(status.result["launchAtLogin"] as? Bool, true)
        XCTAssertEqual(status.result["restoredPools"] as? Bool, true)
        XCTAssertEqual(status.result["restoredPlan"] as? Bool, true)
        let pid = try XCTUnwrap((status.json["app"] as? [String: Any])?["pid"] as? Int)
        daemonPID = pid_t(pid)
        XCTAssertTrue(commandLine(of: pid_t(pid)).contains("--daemon"), "the login start runs without the menu-bar UI")
        XCTAssertTrue(commandLine(of: pid_t(pid)).contains("--login"))

        let slots = try await run(harness, ["slots"])
        XCTAssertEqual((slots.result["plan"] as? [String: Any])?["generation"] as? Int, generation)
        let state = try XCTUnwrap(slots.result["state"] as? String)
        XCTAssertTrue(["pending", "settled", "blocked"].contains(state), state)

        let launched = try launchMenuBar()
        XCTAssertNotEqual(launched.terminationStatus, 0, "the menu-bar app refuses to start while the daemon owns the socket")
        let still = try await run(harness, ["status"])
        XCTAssertEqual(still.result["answeringProcess"] as? String, "daemon")
        XCTAssertEqual((still.json["app"] as? [String: Any])?["pid"] as? Int, pid)

        let disabled = try await run(harness, ["settings", "set", "launchAtLogin", "false"])
        XCTAssertEqual(disabled.exit, 0, disabled.stdoutText)
        XCTAssertFalse(FileManager.default.fileExists(atPath: plist), "turning launch at login off removes the LaunchAgent")
    }
}

private extension CLIBinaryHarnessLoginRestoreTests {
    func startedRig() async throws -> (SlotRig, CLIBinaryHarness) {
        let binary = try CLIBinaryHarness.requireBinary()
        let rig = try await SlotRig()
        rig.world.configurePoolsReady()
        rig.startServer()
        self.rig = rig
        let harness = CLIBinaryHarness(binary: binary, socketPath: rig.socket)
        self.harness = harness
        return (rig, harness)
    }

    func restartAtLogin(_ rig: SlotRig) async throws {
        rig.world.stopPools()
        rig.stopServer()
        rig.startServer(atLogin: true)
        try await waitUntil { rig.world.loginRestore.restoredPools && rig.world.loginRestore.restoredPlan }
    }

    func prepareSlots(_ harness: CLIBinaryHarness, _ rig: SlotRig) async throws {
        try rig.report(applied: 0, running: 0)
        for arguments in [
            ["slots", "role", "add", "qa-1", "--macos"],
            ["slots", "set", "--pool", "1", "--vm", "qa-1"]
        ] {
            let reply = try await run(harness, arguments)
            XCTAssertEqual(reply.exit, 0, arguments.joined(separator: " ") + " " + reply.stdoutText)
        }
        try rig.poolApplies(running: 1)
        await rig.world.slots.tick()
    }

    func run(
        _ harness: CLIBinaryHarness, _ arguments: [String], file: StaticString = #filePath, line: UInt = #line
    ) async throws -> CLIBinaryHarness.Reply {
        let reply = try await harness.run(arguments)
        CLIEnvelope.assertValid(reply, file: file, line: line)
        return reply
    }

    func waitUntil(_ condition: @escaping () -> Bool) async throws {
        for _ in 0 ..< 200 {
            if condition() {
                return
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("timed out waiting for the pool")
    }
}

private extension CLIBinaryHarnessLoginRestoreTests {
    func startedDaemonHarness() throws -> CLIBinaryHarness {
        socketPath = "\(testDirectory.path)/tt-l-\(UUID().uuidString.prefix(8)).sock"
        home = "\(testDirectory.path)/tt-lh-\(UUID().uuidString.prefix(8))"
        try FileManager.default.createDirectory(atPath: home, withIntermediateDirectories: true)
        previousKeychains = Self.userKeychains()
        isolatedKeychain = try prepareIsolatedKeychain()
        savedDefaults = Self.exportDefaults()
        Self.deleteDefaults()
        let binary = try CLIBinaryHarness.requireBinary()
        var built = CLIBinaryHarness(binary: binary, socketPath: socketPath, timeout: 60)
        built.extraEnvironment = isolatedEnvironment()
        harness = built
        return built
    }

    func isolatedEnvironment() -> [String: String] {
        [
            "CFFIXED_USER_HOME": home,
            "HOME": home,
            "TARTELET_CONTROL_TIMEOUT": "5",
            ControlSocket.environmentKey: socketPath
        ]
    }

    func launchAgentPlist() -> String {
        (home as NSString).appendingPathComponent("Library/LaunchAgents/dk.shape.Tartelet.daemon.plist")
    }

    func startDaemon(_ harness: CLIBinaryHarness) async throws {
        let started = try await run(harness, ["daemon", "start"])
        XCTAssertEqual(started.exit, 0, started.stdoutText)
        daemonPID = (started.result["pid"] as? Int).map(pid_t.init)
    }

    func startLoginDaemon() throws {
        let process = Process()
        process.executableURL = try appBinary()
        process.arguments = ["--daemon", "--login"]
        var env = ProcessInfo.processInfo.environment
        isolatedEnvironment().forEach { env[$0.key] = $0.value }
        process.environment = env
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        try process.run()
        daemonPID = process.processIdentifier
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
        XCTFail("the login daemon did not answer status")
        return try await harness.run(["status"])
    }

    func waitForLoginRestore(_ harness: CLIBinaryHarness) async throws -> CLIBinaryHarness.Reply {
        let deadline = Date().addingTimeInterval(20)
        while Date() < deadline {
            let reply = try await harness.run(["status"])
            if reply.exit == 0, reply.result["restoredPools"] as? Bool == true, reply.result["restoredPlan"] as? Bool == true {
                CLIEnvelope.assertValid(reply)
                return reply
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTFail("the login daemon did not restore pools and the plan")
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
        guard savedDefaults != nil || !home.isEmpty else {
            return
        }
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
}
