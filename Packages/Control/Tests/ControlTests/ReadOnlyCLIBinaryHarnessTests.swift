import ControlData
import ControlProtocol
import Darwin
import Foundation
import VirtualMachineDomain
import XCTest

/// Read-only control access through the shipped `tartelet` binary and the CLI binary harness.
@MainActor
final class ReadOnlyCLIBinaryHarnessTests: XCTestCase {
    fileprivate var rig: SlotRig?
    fileprivate var harness: CLIBinaryHarness?
    fileprivate var servers: [ControlServer] = []

    override func tearDown() async throws {
        servers.forEach { $0.stop() }
        servers = []
        if let socket = rig?.socket {
            unlink(socket)
        }
        rig = nil
        harness = nil
        try await super.tearDown()
    }

    func testReadOnlyUsersSettingIsReadableWritableAndHonoursDryRun() async throws {
        let (rig, harness) = try await started()
        serve(rig)

        XCTAssertEqual(socketMode(rig.socket), 0o600, "with no grant the socket stays owner-only")

        let initial = try await run(harness, ["settings", "get", "control.readOnlyUsers"])
        XCTAssertEqual(initial.exit, 0, initial.stdoutText)
        XCTAssertEqual((initial.result["settings"] as? [String: Any])?["control.readOnlyUsers"] as? String, "")

        let dry = try await run(harness, ["settings", "set", "control.readOnlyUsers", "nobody", "--dry-run"])
        XCTAssertEqual(dry.exit, 0, dry.stdoutText)
        XCTAssertEqual(dry.result["dryRun"] as? Bool, true)
        XCTAssertEqual(dry.result["changed"] as? Bool, true)
        let diff = try XCTUnwrap(dry.result["diff"] as? [[String: Any]])
        XCTAssertEqual(diff.count, 1)
        XCTAssertEqual(diff[0]["key"] as? String, "control.readOnlyUsers")
        XCTAssertEqual(diff[0]["old"] as? String, "")
        XCTAssertEqual(diff[0]["new"] as? String, "nobody")
        XCTAssertEqual(rig.world.settings.controlReadOnlyUsers, "", "dry-run saved nothing")

        let saved = try await run(harness, ["settings", "set", "control.readOnlyUsers", "nobody"])
        XCTAssertEqual(saved.exit, 0, saved.stdoutText)
        XCTAssertEqual(saved.result["changed"] as? Bool, true)
        XCTAssertEqual((saved.result["settings"] as? [String: Any])?["control.readOnlyUsers"] as? String, "nobody")
        XCTAssertEqual(socketMode(rig.socket), 0o666, "a saved grant opens the socket so the named user can connect")

        let got = try await run(harness, ["settings", "get", "control.readOnlyUsers"])
        XCTAssertEqual((got.result["settings"] as? [String: Any])?["control.readOnlyUsers"] as? String, "nobody")
        XCTAssertEqual(rig.world.settings.controlReadOnlyUsers, "nobody")

        let unknown = try await run(harness, ["settings", "set", "control.readOnlyUsers", "no-such-local-user"])
        XCTAssertEqual(unknown.exit, 2)
        XCTAssertEqual(unknown.code, "invalidValue")
        XCTAssertEqual(rig.world.settings.controlReadOnlyUsers, "nobody", "an invalid grant leaves the previous list")

        let cleared = try await run(harness, ["settings", "set", "control.readOnlyUsers", ""])
        XCTAssertEqual(cleared.exit, 0, cleared.stdoutText)
        XCTAssertEqual(socketMode(rig.socket), 0o600, "clearing the grant list closes the socket to other users")
    }

    func testGrantedReadOnlyCallerGetsTheSameReadsAsTheOwner() async throws {
        let (rig, harness) = try await started()
        try await prepareWorld(rig)
        serve(rig)
        let grant = try await run(harness, ["settings", "set", "control.readOnlyUsers", "nobody"])
        XCTAssertEqual(grant.exit, 0, grant.stdoutText)

        var owner: [String: CLIBinaryHarness.Reply] = [:]
        for arguments in Self.reads {
            let reply = try await run(harness, arguments)
            XCTAssertEqual(reply.exit, 0, arguments.joined(separator: " ") + " " + reply.stdoutText)
            owner[arguments.joined(separator: " ")] = reply
        }
        let ownerEvents = try await harness.run(["events", "--last", "20", "--duration", "0"])
        XCTAssertEqual(ownerEvents.exit, 0, ownerEvents.stdoutText)

        serve(rig, as: nobodyUID)
        for arguments in Self.reads {
            let reply = try await run(harness, arguments)
            XCTAssertEqual(reply.exit, 0, arguments.joined(separator: " ") + " " + reply.stdoutText)
            let key = arguments.joined(separator: " ")
            XCTAssertEqual(
                comparable(reply.result, command: key) as NSDictionary,
                comparable(owner[key]?.result ?? [:], command: key) as NSDictionary,
                "read-only \(key) matches the owner"
            )
        }
        let grantedEvents = try await harness.run(["events", "--last", "20", "--duration", "0"])
        XCTAssertEqual(grantedEvents.exit, 0, grantedEvents.stdoutText)
        XCTAssertEqual(grantedEvents.stdoutText, ownerEvents.stdoutText, "read-only events matches the owner")

        serve(rig)
        let written = try await run(harness, ["ssh-config"])
        XCTAssertEqual(written.exit, 0, written.stdoutText)
        let before = try String(contentsOf: rig.world.sshConfigGenerated, encoding: .utf8)
        rig.world.host.ipAddresses["ci-mac"] = "192.168.64.88"
        serve(rig, as: nobodyUID)
        let readOnlyStatus = try await run(harness, ["status"])
        XCTAssertEqual(readOnlyStatus.exit, 0, readOnlyStatus.stdoutText)
        XCTAssertEqual(
            try String(contentsOf: rig.world.sshConfigGenerated, encoding: .utf8), before,
            "a read-only caller does not rewrite Tartelet's SSH configuration"
        )
        serve(rig)
        let ownerStatus = try await run(harness, ["status"])
        XCTAssertEqual(ownerStatus.exit, 0, ownerStatus.stdoutText)
        let afterOwner = try String(contentsOf: rig.world.sshConfigGenerated, encoding: .utf8)
        XCTAssertTrue(afterOwner.contains("HostName 192.168.64.88"), afterOwner)
    }

    func testGrantedReadOnlyCallerWritesAreRefusedAndNothingChanges() async throws {
        let (rig, harness) = try await started()
        try await prepareWorld(rig)
        serve(rig)
        let granted = try await run(harness, ["settings", "set", "control.readOnlyUsers", "nobody"])
        XCTAssertEqual(granted.exit, 0)
        let before = snapshot(rig)

        serve(rig, as: nobodyUID)
        for arguments in Self.writes {
            let reply = try await run(harness, arguments)
            XCTAssertEqual(reply.exit, 77, arguments.joined(separator: " ") + " " + reply.stdoutText)
            XCTAssertEqual(reply.code, "readOnly", arguments.joined(separator: " "))
            XCTAssertEqual(reply.json["ok"] as? Bool, false)
            XCTAssertNotNil(reply.error?["message"] as? String)
        }
        XCTAssertEqual(snapshot(rig), before, "a refused write changes nothing")

        serve(rig)
        let owner = try await run(harness, ["settings", "get", "cpuOvercommit"])
        XCTAssertEqual((owner.result["settings"] as? [String: Any])?["cpuOvercommit"] as? Int, 1)
        XCTAssertFalse(rig.world.pools.fleet(.macOS).isStarted)
        XCTAssertFalse(rig.world.pools.fleet(.linux).isStarted)
    }

    func testCallerWithNoGrantIsRefusedEntirely() async throws {
        let (rig, harness) = try await started()
        try await prepareWorld(rig)
        serve(rig, as: daemonUID)

        for arguments in Self.reads + [["settings", "get"], ["pool", "start"], ["settings", "set", "cpuOvercommit", "2"]] {
            let reply = try await run(harness, arguments)
            XCTAssertEqual(reply.exit, 77, arguments.joined(separator: " ") + " " + reply.stdoutText)
            XCTAssertEqual(reply.code, "forbidden", arguments.joined(separator: " "))
        }
        let events = try await harness.run(["events", "--duration", "0"])
        XCTAssertEqual(events.exit, 77, events.stdoutText)
        XCTAssertEqual(events.code, "forbidden")
        XCTAssertEqual(rig.world.settings.cpuOvercommit, 1)
        XCTAssertFalse(rig.world.pools.fleet(.linux).isStarted)
    }

    func testReadOnlyResultsNeverIncludeSecretValues() async throws {
        let (rig, harness) = try await started()
        try await prepareWorld(rig)
        rig.world.ssh[.linux]?.username = "runner-never-printed"
        rig.world.ssh[.linux]?.password = "pa55-never-printed"
        rig.world.gitHub.appId = "424242"
        rig.world.gitHub.privateKey = Data("-----BEGIN KEY never printed-----".utf8)
        serve(rig)
        let granted = try await run(harness, ["settings", "set", "control.readOnlyUsers", "nobody"])
        XCTAssertEqual(granted.exit, 0)

        serve(rig, as: nobodyUID)
        let secrets = ["pa55-never-printed", "runner-never-printed", "424242", "never printed"]
        for arguments in Self.reads + [["settings", "get", "gitHub.privateKey"]] {
            let reply = try await run(harness, arguments)
            XCTAssertEqual(reply.exit, 0, arguments.joined(separator: " ") + " " + reply.stdoutText)
            for secret in secrets {
                XCTAssertFalse(reply.stdoutText.contains(secret), "\(arguments) printed a secret")
                XCTAssertFalse(reply.stderr.contains(secret), "\(arguments) logged a secret")
                XCTAssertFalse(rig.logs.text.contains(secret), "\(arguments) logged a secret")
            }
        }
        let events = try await harness.run(["events", "--last", "20", "--duration", "0"])
        XCTAssertEqual(events.exit, 0, events.stdoutText)
        for secret in secrets {
            XCTAssertFalse(events.stdoutText.contains(secret), "events printed a secret")
            XCTAssertFalse(events.stderr.contains(secret), "events logged a secret")
            XCTAssertFalse(rig.logs.text.contains(secret), "events logged a secret")
        }
        let status = try await run(harness, ["status"])
        XCTAssertEqual(((status.result["gitHub"] as? [String: Any])?["privateKey"] as? String), "set")
        XCTAssertEqual(((status.result["pools"] as? [String: [String: Any]])?["linux"]?["sshLogin"] as? String), "set")
        let key = try await run(harness, ["settings", "get", "gitHub.appID"])
        XCTAssertEqual((key.result["settings"] as? [String: Any])?["gitHub.appID"] as? String, "set")
        let auth = try await run(harness, ["auth", "status"])
        let credentials = try XCTUnwrap(auth.result["credentials"] as? [String: [String: Any]])
        XCTAssertEqual(credentials["gitHub.privateKey"]?["state"] as? String, "set")
        XCTAssertEqual(credentials["linux.sshPassword"]?["state"] as? String, "set")
    }

    func testSchemaDescribesTheSettingAndTheReadOnlyRefusalAndHarnessValidatesReplies() async throws {
        let (rig, harness) = try await started()
        try await prepareWorld(rig)
        serve(rig)

        let schemaReply = try await run(harness, ["schema"])
        let commands = try XCTUnwrap(schemaReply.result["commands"] as? [[String: Any]])
        let envelope = try XCTUnwrap(schemaReply.result["envelope"] as? [String: Any])
        let transport = try XCTUnwrap(schemaReply.result["transportErrors"] as? [[String: Any]])
        XCTAssertTrue(
            transport.contains { $0["code"] as? String == "readOnly" && $0["exit"] as? Int == 77 },
            "schema documents the read-only refusal"
        )
        XCTAssertTrue(
            transport.contains { $0["code"] as? String == "forbidden" && $0["exit"] as? Int == 77 },
            "schema still documents a caller with no grant"
        )

        let byName = Dictionary(uniqueKeysWithValues: commands.compactMap { command -> (String, [String: Any])? in
            guard let name = (command["words"] as? [String])?.joined(separator: " ") else {
                return nil
            }
            return (name, command)
        })
        let getDetails = (byName["settings get"]?["details"] as? String) ?? ""
        let setDetails = (byName["settings set"]?["details"] as? String) ?? ""
        XCTAssertTrue(getDetails.contains("control.readOnlyUsers"), "settings get documents the grant list")
        XCTAssertTrue(setDetails.contains("control.readOnlyUsers"), "settings set documents the grant list")
        for command in commands where command["writes"] as? Bool == true {
            let name = (command["words"] as? [String])?.joined(separator: " ") ?? "?"
            let errors = command["errors"] as? [[String: Any]] ?? []
            XCTAssertTrue(
                errors.contains { $0["code"] as? String == "readOnly" && $0["exit"] as? Int == 77 },
                "\(name) documents the read-only refusal"
            )
        }

        func check(_ arguments: [String], command name: String) async throws -> CLIBinaryHarness.Reply {
            let reply = try await run(harness, arguments)
            ControlJSONSchemaCheck.assertValid(reply.json, schema: envelope)
            let command = try XCTUnwrap(byName[name])
            if reply.ok {
                let schema = try XCTUnwrap(command["resultSchema"] as? [String: Any])
                ControlJSONSchemaCheck.assertValid(try XCTUnwrap(reply.json["result"]), schema: schema)
            } else {
                let schema = try XCTUnwrap(command["errorSchema"] as? [String: Any])
                ControlJSONSchemaCheck.assertValid(try XCTUnwrap(reply.json["error"]), schema: schema)
            }
            return reply
        }

        _ = try await check(["settings", "get", "control.readOnlyUsers"], command: "settings get")
        _ = try await check(["settings", "set", "control.readOnlyUsers", "nobody", "--dry-run"], command: "settings set")
        _ = try await check(["settings", "set", "control.readOnlyUsers", "nobody"], command: "settings set")
        _ = try await check(["settings", "set", "control.readOnlyUsers", "no-such-local-user"], command: "settings set")

        serve(rig, as: nobodyUID)
        _ = try await check(["status"], command: "status")
        let refused = try await check(["settings", "set", "cpuOvercommit", "3"], command: "settings set")
        XCTAssertEqual(refused.exit, 77)
        XCTAssertEqual(refused.code, "readOnly")

        serve(rig, as: daemonUID)
        let forbidden = try await check(["status"], command: "status")
        XCTAssertEqual(forbidden.exit, 77)
        XCTAssertEqual(forbidden.code, "forbidden")
    }

    func testHooksListShowsAReadOnlyCallerNeitherAHooksCommandNorWhatItPrinted() async throws {
        let (rig, harness) = try await started()
        serve(rig)
        let grant = try await run(harness, ["settings", "set", "control.readOnlyUsers", "nobody"])
        XCTAssertEqual(grant.exit, 0, grant.stdoutText)
        let planted = "planted-hook-secret-never-shown"
        let saved = try await run(harness, ["hooks", "set", "poolStarted", "echo 'Authorization: token \(planted)'"])
        XCTAssertEqual(saved.exit, 0, saved.stdoutText)
        let ran = try await run(harness, ["hooks", "test", "poolStarted"])
        XCTAssertEqual(ran.exit, 0, ran.stdoutText)
        let owner = try await run(harness, ["hooks", "list"])
        XCTAssertTrue(owner.stdoutText.contains(planted), "the owner still sees the command and its output")

        serve(rig, as: nobodyUID)
        let readOnly = try await run(harness, ["hooks", "list"])
        XCTAssertEqual(readOnly.exit, 0, readOnly.stdoutText)
        XCTAssertFalse(readOnly.stdoutText.contains(planted), "a read-only caller must not read a hook's command or output")
        let hooks = try XCTUnwrap(readOnly.result["hooks"] as? [[String: Any]])
        XCTAssertEqual(hooks.map { $0["event"] as? String }, ["poolStarted"], "the hook is still listed")
        XCTAssertEqual((hooks.first?["lastResult"] as? [String: Any])?["exit"] as? Int, 0, "and so is how its last run ended")
    }
}

private extension ReadOnlyCLIBinaryHarnessTests {
    func started() async throws -> (SlotRig, CLIBinaryHarness) {
        let binary = try CLIBinaryHarness.requireBinary()
        let rig = try await SlotRig()
        self.rig = rig
        let harness = CLIBinaryHarness(binary: binary, socketPath: rig.socket)
        self.harness = harness
        return (rig, harness)
    }

    func serve(_ rig: SlotRig, as uid: uid_t? = nil) {
        servers.forEach { $0.stop() }
        servers = []
        unlink(rig.socket)
        let world = rig.world
        let suiteName = world.suiteName
        let peerUID: @Sendable (Int32) -> uid_t?
        if let uid {
            peerUID = { _ in uid }
        } else {
            peerUID = ControlServer.peerUID
        }
        let server = ControlServer(
            socketPath: rig.socket, logger: rig.logs, peerUID: peerUID,
            readOnlyAccess: { caller in
                ControlAccess.isGranted(caller, names: ControlAccess.savedNames(suiteName: suiteName))
            },
            sharesSocket: {
                !ControlAccess.names(in: ControlAccess.savedNames(suiteName: suiteName)).isEmpty
            },
            stream: { request, write in
                await world.service.stream(request, write: write)
            },
            handle: { request in
                await world.service.handle(request)
            }
        )
        XCTAssertEqual(server.start(), .listening, "control server listens at \(rig.socket)")
        servers.append(server)
    }

    func run(
        _ harness: CLIBinaryHarness, _ arguments: [String], file: StaticString = #filePath, line: UInt = #line
    ) async throws -> CLIBinaryHarness.Reply {
        let reply = try await harness.run(arguments)
        CLIEnvelope.assertValid(reply, file: file, line: line)
        return reply
    }

    var nobodyUID: uid_t {
        getpwnam("nobody")!.pointee.pw_uid
    }

    var daemonUID: uid_t {
        getpwnam("daemon")!.pointee.pw_uid
    }

    static let reads: [[String]] = [
        ["status"],
        ["capacity"],
        ["vm", "list"],
        ["vm", "ip", "ci-mac"],
        ["vm", "wait", "ci-mac", "--timeout", "1"],
        ["history"],
        ["images", "list"],
        ["slots"],
        ["slots", "roles"],
        ["slots", "preset", "list"],
        ["settings", "get"],
        ["settings", "get", "cpuOvercommit"],
        ["auth", "status"],
        ["logs", "export"],
        ["allocation", "check"],
        ["analytics", "host"],
        ["analytics", "steps"],
        ["analytics", "tests"],
        ["analytics", "cache"],
        ["analytics", "selective"],
        ["analytics", "snapshot"],
        ["analytics", "diagnose"],
        ["analytics", "autotune", "status"],
        ["tasks"],
        ["tasks", "--all"],
        ["audit"],
        ["hooks", "list"]
    ]

    static let writes: [[String]] = [
        ["pool", "start"],
        ["pool", "stop"],
        ["pool", "drain"],
        ["vm", "start", "ci-mac"],
        ["vm", "stop", "ci-mac"],
        ["vm", "exec", "ci-mac", "--", "/usr/bin/true"],
        ["vm", "copy-file", "ci-mac", "--to-guest", "/tmp/a", "/tmp/b"],
        ["vm", "add", "linux-1"],
        ["vm", "copy", "ci-mac", "--as", "desk-copy"],
        ["vm", "remove", "ci-mac"],
        ["vm", "protect", "ci-mac"],
        ["vm", "protect", "ci-mac", "on"],
        ["vm", "launcher", "qa-1"],
        ["vm", "launcher", "qa-1", "--cpus", "2"],
        ["vm", "prune"],
        ["vm", "prune", "--dry-run"],
        ["slots", "role", "add", "linux-1"],
        ["slots", "role", "remove", "qa-1"],
        ["slots", "role", "restart", "qa-1", "--on"],
        ["slots", "set", "--pool", "1"],
        ["slots", "switch", "pool", "qa-1"],
        ["slots", "drain"],
        ["slots", "use", "two-runners"],
        ["slots", "cancel"],
        ["slots", "preset", "save", "one-runner", "--pool", "1"],
        ["slots", "preset", "remove", "two-runners"],
        ["settings", "set", "cpuOvercommit", "3"],
        ["settings", "set", "keepAwake", "true"],
        ["settings", "set", "control.readOnlyUsers", ""],
        ["auth", "set", "linux.sshPassword", "--env", "TARTELET_READ_ONLY_SECRET"],
        ["auth", "clear", "linux.sshPassword"],
        ["history", "import"],
        ["analytics", "report"],
        ["allocation", "apply"],
        ["allocation", "apply", "--dry-run"],
        ["analytics", "autotune", "enable"],
        ["analytics", "autotune", "disable"],
        ["analytics", "autotune", "run"],
        ["analytics", "autotune", "run", "--dry-run"],
        ["ssh-config"],
        ["ssh-config", "--print"],
        ["ssh-config", "--install"],
        ["ssh-config", "--uninstall"],
        ["daemon", "stop"],
        ["analytics", "fleet"],
        ["hooks", "set", "poolStarted", "true"],
        ["hooks", "remove", "poolStarted"],
        ["hooks", "test", "poolStarted"]
    ]

    func prepareWorld(_ rig: SlotRig) async throws {
        rig.world.configurePoolsReady()
        rig.world.settings[pool: .macOS, \.virtualMachine] = .virtualMachine("mac-template")
        rig.world.settings[pool: .linux, \.virtualMachine] = .virtualMachine("linux-template")
        rig.world.host.libraries[rig.world.selectedLibrary, default: [:]]["ci-mac"] = .running
        let id = ManualMachineID(library: rig.world.selectedLibrary, name: "ci-mac")
        if !rig.world.host.running.contains(id) {
            rig.world.host.running.append(id)
        }
        rig.world.host.ipAddresses["ci-mac"] = "192.168.64.21"
        try rig.report(applied: 0, running: 0)
    }

    /// History durations are measured to the moment of the read, so two reads a second apart differ only there.
    /// Log export includes whatever the server has written since the previous read.
    /// A snapshot is stamped with the moment it was exported.
    func comparable(_ result: [String: Any], command: String) -> [String: Any] {
        if command == "history" {
            return strippingLiveDurations(result) as? [String: Any] ?? result
        }
        if command == "logs export" {
            var stripped = result
            stripped["logs"] = ""
            stripped["bytes"] = 0
            return stripped
        }
        if command == "analytics snapshot" {
            var stripped = result
            stripped["exportedAt"] = ""
            return stripped
        }
        return result
    }

    func strippingLiveDurations(_ value: Any) -> Any {
        if let dictionary = value as? [String: Any] {
            return Dictionary(uniqueKeysWithValues: dictionary.map { key, nested in
                (key, key == "seconds" || key.hasSuffix("Seconds") ? 0 : strippingLiveDurations(nested))
            })
        }
        if let array = value as? [Any] {
            return array.map(strippingLiveDurations)
        }
        return value
    }

    func socketMode(_ path: String) -> Int {
        var status = stat()
        XCTAssertEqual(lstat(path, &status), 0, path)
        return Int(status.st_mode & 0o777)
    }

    func snapshot(_ rig: SlotRig) -> WorldSnapshot {
        WorldSnapshot(
            cpuOvercommit: rig.world.settings.cpuOvercommit,
            readOnlyUsers: rig.world.settings.controlReadOnlyUsers,
            macOSStarted: rig.world.pools.fleet(.macOS).isStarted,
            linuxStarted: rig.world.pools.fleet(.linux).isStarted,
            machines: rig.world.manualMachines.machines.map(\.id.name).sorted(),
            linuxCount: rig.world.settings[pool: .linux, \.numberOfVirtualMachines],
            linuxPasswordSet: !(rig.world.ssh[.linux]?.password ?? "").isEmpty,
            sshConfigExists: FileManager.default.fileExists(atPath: rig.world.sshConfigGenerated.path),
            userSSHConfigExists: FileManager.default.fileExists(atPath: rig.world.userSSHConfig.path)
        )
    }
}

private struct WorldSnapshot: Equatable {
    var cpuOvercommit: Int
    var readOnlyUsers: String
    var macOSStarted: Bool
    var linuxStarted: Bool
    var machines: [String]
    var linuxCount: Int
    var linuxPasswordSet: Bool
    var sshConfigExists: Bool
    var userSSHConfigExists: Bool
}
