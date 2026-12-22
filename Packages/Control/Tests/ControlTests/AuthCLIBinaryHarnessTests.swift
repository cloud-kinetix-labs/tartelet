import ControlData
import ControlProtocol
import Foundation
import GitHubDomain
import SettingsDomain
import VirtualMachineDomain
import XCTest

/// `auth status|set|clear` through the shipped `tartelet` binary and the CLI binary harness.
@MainActor
final class AuthCLIBinaryHarnessTests: XCTestCase {
    /// Distinctive so a leak is obvious; never a real credential.
    private static let planted = "planted-secret-NEVER-PRINT-9f3a"
    private static let credentials = [
        "gitHub.appID", "gitHub.privateKey",
        "macOS.sshUsername", "macOS.sshPassword",
        "linux.sshUsername", "linux.sshPassword"
    ]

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
        rig.startServer()
        self.rig = rig
        let harness = CLIBinaryHarness(binary: binary, socketPath: rig.socket)
        self.harness = harness
        return (rig, harness)
    }

    private func run(
        _ harness: CLIBinaryHarness, _ arguments: [String], stdin: Data? = nil, environment: [String: String] = [:],
        file: StaticString = #filePath, line: UInt = #line
    ) async throws -> CLIBinaryHarness.Reply {
        let reply = try await harness.run(arguments, environment: environment, stdin: stdin)
        CLIEnvelope.assertValid(reply, file: file, line: line)
        return reply
    }

    private func assertNoSecret(
        _ reply: CLIBinaryHarness.Reply, _ secrets: [String], logs: String = "",
        file: StaticString = #filePath, line: UInt = #line
    ) {
        for secret in secrets where !secret.isEmpty {
            XCTAssertFalse(reply.stdoutText.contains(secret), "stdout leaked a secret", file: file, line: line)
            XCTAssertFalse(reply.stderr.contains(secret), "stderr leaked a secret", file: file, line: line)
            XCTAssertFalse(logs.contains(secret), "logs leaked a secret", file: file, line: line)
            if let error = reply.error {
                let encoded = (try? JSONSerialization.data(withJSONObject: error)).flatMap { String(bytes: $0, encoding: .utf8) } ?? ""
                XCTAssertFalse(encoded.contains(secret), "error envelope leaked a secret", file: file, line: line)
            }
            let encoded = (try? JSONSerialization.data(withJSONObject: reply.json)).flatMap { String(bytes: $0, encoding: .utf8) } ?? ""
            XCTAssertFalse(encoded.contains(secret), "envelope leaked a secret", file: file, line: line)
        }
    }

    func testAuthStatusReportsEachCredentialAsSetOrUnsetWithoutAnyValue() async throws {
        let (rig, harness) = try await started()
        rig.world.gitHub.appId = Self.planted
        rig.world.gitHub.privateKey = Data("-----BEGIN KEY \(Self.planted)-----".utf8)
        rig.world.ssh[.linux]?.username = "runner-\(Self.planted)"
        rig.world.ssh[.linux]?.password = Self.planted

        let reply = try await run(harness, ["auth", "status"])
        XCTAssertEqual(reply.exit, 0)
        let credentials = try XCTUnwrap(reply.result["credentials"] as? [String: [String: Any]])
        XCTAssertEqual(Set(credentials.keys), Set(Self.credentials))
        XCTAssertEqual(credentials["gitHub.appID"]?["state"] as? String, "set")
        XCTAssertEqual(credentials["gitHub.privateKey"]?["state"] as? String, "set")
        XCTAssertEqual(credentials["linux.sshUsername"]?["state"] as? String, "set")
        XCTAssertEqual(credentials["linux.sshPassword"]?["state"] as? String, "set")
        XCTAssertEqual(credentials["macOS.sshUsername"]?["state"] as? String, "unset")
        XCTAssertEqual(credentials["macOS.sshPassword"]?["state"] as? String, "unset")
        XCTAssertEqual(credentials["gitHub.privateKey"]?["works"] as? Bool, false, "a stored value that is not a key does not work")
        XCTAssertNil(credentials["linux.sshPassword"]?["works"], "SSH cannot be proven from the store alone")
        for (_, entry) in credentials {
            XCTAssertNil(entry["value"])
            XCTAssertFalse(entry.keys.contains("value"))
            XCTAssertFalse(entry.keys.contains("prefix"))
            XCTAssertFalse(entry.keys.contains("suffix"))
        }
        assertNoSecret(reply, [Self.planted, "runner-\(Self.planted)"], logs: rig.logs.text)

        let status = try await run(harness, ["status"])
        XCTAssertEqual((status.result["gitHub"] as? [String: Any])?["appID"] as? String, "set")
        XCTAssertEqual((status.result["gitHub"] as? [String: Any])?["privateKey"] as? String, "set")
        XCTAssertEqual(((status.result["pools"] as? [String: [String: Any]])?["linux"])?["sshLogin"] as? String, "set")
        XCTAssertEqual(((status.result["pools"] as? [String: [String: Any]])?["macOS"])?["sshLogin"] as? String, "unset")
        assertNoSecret(status, [Self.planted], logs: rig.logs.text)
    }

    func testAuthStatusReportsWhenAGitHubKeyAndAppIDCanSign() async throws {
        let (rig, harness) = try await started()
        let pem = try PrivateKeyFixture.pem()
        rig.world.gitHub.appId = "424242"
        rig.world.gitHub.privateKey = pem

        let reply = try await run(harness, ["auth", "status"])
        XCTAssertEqual(reply.exit, 0)
        let credentials = try XCTUnwrap(reply.result["credentials"] as? [String: [String: Any]])
        XCTAssertEqual(credentials["gitHub.appID"]?["works"] as? Bool, true)
        XCTAssertEqual(credentials["gitHub.privateKey"]?["works"] as? Bool, true)
        let fragment = String(decoding: pem, as: UTF8.self).split(separator: "\n").dropFirst().first.map(String.init) ?? ""
        XCTAssertFalse(fragment.isEmpty)
        assertNoSecret(reply, ["424242", fragment, String(decoding: pem, as: UTF8.self)], logs: rig.logs.text)
    }

    func testAuthSetStripsExactlyOneTrailingLineEnding() async throws {
        let (rig, harness) = try await started()
        for ending in ["\n", "\r\n", "\r"] {
            let reply = try await run(
                harness, ["auth", "set", "linux.sshPassword", "--stdin"], stdin: Data((Self.planted + ending).utf8)
            )
            XCTAssertEqual(reply.exit, 0)
            XCTAssertTrue(rig.world.ssh[.linux]?.password == Self.planted, "Unexpected trim for \(ending.debugDescription)")
        }
        let repeated = try await run(
            harness, ["auth", "set", "linux.sshPassword", "--stdin"], stdin: Data((Self.planted + "\r\n\r\n").utf8)
        )
        XCTAssertEqual(repeated.exit, 0)
        XCTAssertTrue(rig.world.ssh[.linux]?.password == Self.planted + "\r\n")

        let blank = try await run(harness, ["auth", "set", "linux.sshPassword", "--stdin"], stdin: Data("\r\n".utf8))
        XCTAssertEqual(blank.exit, 2)
        XCTAssertEqual(blank.code, "emptyInput")
        XCTAssertTrue(rig.world.ssh[.linux]?.password == Self.planted + "\r\n")
    }

    func testAuthSetReadsStdinAndTheSettingsStoreAgrees() async throws {
        let (rig, harness) = try await started()
        let set = try await run(
            harness, ["auth", "set", "linux.sshPassword", "--stdin"], stdin: Data((Self.planted + "\n").utf8)
        )
        XCTAssertEqual(set.exit, 0)
        XCTAssertEqual(set.result["credential"] as? String, "linux.sshPassword")
        XCTAssertEqual(set.result["state"] as? String, "set")
        XCTAssertEqual(rig.world.ssh[.linux]?.password, Self.planted, "the Settings window reads the same store")
        assertNoSecret(set, [Self.planted], logs: rig.logs.text)

        let auth = try await run(harness, ["auth", "status"])
        XCTAssertEqual((auth.result["credentials"] as? [String: [String: Any]])?["linux.sshPassword"]?["state"] as? String, "set")
        assertNoSecret(auth, [Self.planted], logs: rig.logs.text)

        let username = try await run(harness, ["auth", "set", "linux.sshUsername", "--stdin"], stdin: Data("runner\n".utf8))
        XCTAssertEqual(username.exit, 0)
        XCTAssertEqual(rig.world.ssh[.linux]?.username, "runner")

        let status = try await run(harness, ["status"])
        XCTAssertEqual(((status.result["pools"] as? [String: [String: Any]])?["linux"])?["sshLogin"] as? String, "set")
        let settings = try await run(harness, ["settings", "get", "linux.sshLogin"])
        XCTAssertEqual((settings.result["settings"] as? [String: Any])?["linux.sshLogin"] as? String, "set")
        assertNoSecret(status, [Self.planted], logs: rig.logs.text)
        assertNoSecret(settings, [Self.planted], logs: rig.logs.text)
    }

    func testAuthSetReadsAnEnvironmentVariable() async throws {
        let (rig, harness) = try await started()
        let set = try await run(
            harness, ["auth", "set", "gitHub.appID", "--env", "TARTELET_AUTH_SECRET"],
            environment: ["TARTELET_AUTH_SECRET": Self.planted]
        )
        XCTAssertEqual(set.exit, 0)
        XCTAssertEqual(rig.world.gitHub.appId, Self.planted)
        assertNoSecret(set, [Self.planted], logs: rig.logs.text)

        let auth = try await run(harness, ["auth", "status"])
        XCTAssertEqual((auth.result["credentials"] as? [String: [String: Any]])?["gitHub.appID"]?["state"] as? String, "set")
        assertNoSecret(auth, [Self.planted], logs: rig.logs.text)
    }

    func testAuthSetStoresAPrivateKeyTheSettingsWindowWouldKeep() async throws {
        let (rig, harness) = try await started()
        let pem = try PrivateKeyFixture.pem()
        let set = try await run(harness, ["auth", "set", "gitHub.privateKey", "--stdin"], stdin: pem)
        XCTAssertEqual(set.exit, 0)
        XCTAssertEqual(rig.world.gitHub.privateKey, pem)
        let fragment = String(decoding: pem, as: UTF8.self).split(separator: "\n").dropFirst().first.map(String.init) ?? ""
        assertNoSecret(set, [fragment, String(decoding: pem, as: UTF8.self)], logs: rig.logs.text)

        let auth = try await run(harness, ["auth", "status"])
        XCTAssertEqual((auth.result["credentials"] as? [String: [String: Any]])?["gitHub.privateKey"]?["state"] as? String, "set")
        XCTAssertEqual((auth.result["credentials"] as? [String: [String: Any]])?["gitHub.privateKey"]?["works"] as? Bool, true)
        assertNoSecret(auth, [fragment], logs: rig.logs.text)
    }

    func testASecretOnTheCommandLineIsAUsageErrorThatDoesNotRepeatIt() async throws {
        let (rig, harness) = try await started()
        rig.world.gitHub.appId = "already-set"

        let trailing = try await run(harness, ["auth", "set", "gitHub.appID", Self.planted, "--stdin"], stdin: Data("other\n".utf8))
        XCTAssertEqual(trailing.exit, 2)
        XCTAssertEqual(trailing.code, "usage")
        XCTAssertFalse((trailing.error?["message"] as? String ?? "").contains(Self.planted))
        assertNoSecret(trailing, [Self.planted], logs: rig.logs.text)
        XCTAssertEqual(rig.world.gitHub.appId, "already-set")

        let afterStdin = try await run(
            harness, ["auth", "set", "gitHub.appID", "--stdin", Self.planted], stdin: Data("other\n".utf8)
        )
        XCTAssertEqual(afterStdin.exit, 2)
        XCTAssertEqual(afterStdin.code, "usage")
        XCTAssertFalse((afterStdin.error?["message"] as? String ?? "").contains(Self.planted))
        assertNoSecret(afterStdin, [Self.planted], logs: rig.logs.text)
        XCTAssertEqual(rig.world.gitHub.appId, "already-set")

        let unknownAuth = try await run(harness, ["auth", Self.planted])
        XCTAssertEqual(unknownAuth.exit, 2)
        XCTAssertFalse((unknownAuth.error?["message"] as? String ?? "").contains(Self.planted))
        assertNoSecret(unknownAuth, [Self.planted], logs: rig.logs.text)
    }

    func testAuthClearRemovesACredentialAndClearingAnUnsetOneSucceeds() async throws {
        let (rig, harness) = try await started()
        rig.world.ssh[.macOS]?.password = Self.planted
        rig.world.ssh[.macOS]?.username = "admin"

        let cleared = try await run(harness, ["auth", "clear", "macOS.sshPassword"])
        XCTAssertEqual(cleared.exit, 0)
        XCTAssertEqual(cleared.result["state"] as? String, "unset")
        XCTAssertNil(rig.world.ssh[.macOS]?.password)
        XCTAssertEqual(rig.world.ssh[.macOS]?.username, "admin", "clearing one credential leaves the others")
        assertNoSecret(cleared, [Self.planted], logs: rig.logs.text)

        let again = try await run(harness, ["auth", "clear", "macOS.sshPassword"])
        XCTAssertEqual(again.exit, 0)
        XCTAssertEqual(again.result["state"] as? String, "unset")

        let auth = try await run(harness, ["auth", "status"])
        XCTAssertEqual((auth.result["credentials"] as? [String: [String: Any]])?["macOS.sshPassword"]?["state"] as? String, "unset")
        let status = try await run(harness, ["status"])
        XCTAssertEqual(((status.result["pools"] as? [String: [String: Any]])?["macOS"])?["sshLogin"] as? String, "unset")
        assertNoSecret(auth, [Self.planted], logs: rig.logs.text)
    }

    func testEmptyInputUnknownNameAndStoreFailureHaveDeterministicErrors() async throws {
        let (rig, harness) = try await started()
        rig.world.gitHub.appId = "already-set"

        let empty = try await run(harness, ["auth", "set", "gitHub.appID", "--stdin"], stdin: Data())
        XCTAssertEqual(empty.exit, 2)
        XCTAssertEqual(empty.code, "emptyInput")
        XCTAssertEqual(rig.world.gitHub.appId, "already-set")

        let blank = try await run(harness, ["auth", "set", "gitHub.appID", "--stdin"], stdin: Data("\n".utf8))
        XCTAssertEqual(blank.exit, 2)
        XCTAssertEqual(blank.code, "emptyInput")

        let missingEnv = try await run(harness, ["auth", "set", "gitHub.appID", "--env", "TARTELET_AUTH_MISSING"])
        XCTAssertEqual(missingEnv.exit, 2)
        XCTAssertEqual(missingEnv.code, "emptyInput")

        let unknown = try await run(harness, ["auth", "clear", "no-such-credential"])
        XCTAssertEqual(unknown.exit, 2)
        XCTAssertEqual(unknown.code, "notFound")
        XCTAssertTrue((unknown.error?["message"] as? String ?? "").contains("no-such-credential"))

        let unknownSet = try await run(
            harness, ["auth", "set", "no-such-credential", "--stdin"], stdin: Data((Self.planted + "\n").utf8)
        )
        XCTAssertEqual(unknownSet.exit, 2)
        XCTAssertEqual(unknownSet.code, "notFound")
        assertNoSecret(unknownSet, [Self.planted], logs: rig.logs.text)

        rig.world.gitHub.failWrites = true
        let failed = try await run(
            harness, ["auth", "set", "gitHub.appID", "--stdin"], stdin: Data((Self.planted + "\n").utf8)
        )
        XCTAssertEqual(failed.exit, 70)
        XCTAssertEqual(failed.code, "storeFailed")
        XCTAssertEqual(rig.world.gitHub.appId, "already-set")
        assertNoSecret(failed, [Self.planted], logs: rig.logs.text)

        rig.world.gitHub.failWrites = false
        rig.world.ssh[.linux]?.failWrites = true
        rig.world.ssh[.linux]?.password = "kept"
        let sshFailed = try await run(
            harness, ["auth", "clear", "linux.sshPassword"]
        )
        XCTAssertEqual(sshFailed.exit, 70)
        XCTAssertEqual(sshFailed.code, "storeFailed")
        XCTAssertEqual(rig.world.ssh[.linux]?.password, "kept")
    }

    func testInvalidPrivateKeyIsRefusedWithoutRepeatingIt() async throws {
        let (rig, harness) = try await started()
        let bogus = Data("-----BEGIN KEY \(Self.planted)-----\n".utf8)
        let refused = try await run(harness, ["auth", "set", "gitHub.privateKey", "--stdin"], stdin: bogus)
        XCTAssertEqual(refused.exit, 2)
        XCTAssertEqual(refused.code, "invalidValue")
        XCTAssertNil(rig.world.gitHub.privateKey)
        assertNoSecret(refused, [Self.planted], logs: rig.logs.text)
    }

    func testAuthCommandsExit69WhenNoAppIsRunning() async throws {
        let binary = try CLIBinaryHarness.requireBinary()
        let missing = "/tmp/tt-cli-missing-\(UUID().uuidString.prefix(8)).sock"
        let harness = CLIBinaryHarness(binary: binary, socketPath: missing)
        for arguments in [["auth", "status"], ["auth", "set", "gitHub.appID", "--stdin"], ["auth", "clear", "gitHub.appID"]] {
            let reply = try await harness.run(
                arguments, stdin: arguments.contains("--stdin") ? Data((Self.planted + "\n").utf8) : nil
            )
            CLIEnvelope.assertValid(reply)
            XCTAssertEqual(reply.exit, 69, arguments.joined(separator: " "))
            XCTAssertEqual(reply.code, "not-running")
            assertNoSecret(reply, [Self.planted])
        }
    }

    func testSchemaAndHelpDescribeAuthCommandsAndRealRepliesMatchThoseSchemas() async throws {
        let (rig, harness) = try await started()
        _ = rig
        let schemaReply = try await run(harness, ["schema"])
        let commands = try XCTUnwrap(schemaReply.result["commands"] as? [[String: Any]])
        let envelope = try XCTUnwrap(schemaReply.result["envelope"] as? [String: Any])
        let byName = Dictionary(uniqueKeysWithValues: commands.compactMap { command -> (String, [String: Any])? in
            guard let name = (command["words"] as? [String])?.joined(separator: " ") else {
                return nil
            }
            return (name, command)
        })

        let status = try XCTUnwrap(byName["auth status"])
        let set = try XCTUnwrap(byName["auth set"])
        let clear = try XCTUnwrap(byName["auth clear"])
        XCTAssertEqual(set["arguments"] as? [String], ["CREDENTIAL"])
        XCTAssertEqual(clear["arguments"] as? [String], ["CREDENTIAL"])
        let setFlags = (set["flags"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }
        XCTAssertEqual(Set(setFlags), ["--stdin", "--env"])
        XCTAssertEqual(set["writes"] as? Bool, true)
        XCTAssertEqual(clear["writes"] as? Bool, true)
        XCTAssertEqual(status["writes"] as? Bool, false)
        let setDetails = (set["details"] as? String ?? "") + (set["summary"] as? String ?? "")
        XCTAssertTrue(setDetails.contains("--stdin"))
        XCTAssertTrue(setDetails.contains("--env") || setDetails.lowercased().contains("environment"))
        let setErrors = (set["errors"] as? [[String: Any]] ?? []).compactMap { $0["code"] as? String }
        XCTAssertTrue(setErrors.contains("emptyInput"))
        XCTAssertTrue(setErrors.contains("notFound"))
        XCTAssertTrue(setErrors.contains("storeFailed"))
        let clearDetails = (clear["details"] as? String ?? "") + (clear["summary"] as? String ?? "")
        XCTAssertTrue(clearDetails.lowercased().contains("unset") || clearDetails.lowercased().contains("already"))

        let help = try await run(harness, ["help", "auth set"])
        let text = help.result["text"] as? String ?? ""
        XCTAssertTrue(text.contains("--stdin"))
        XCTAssertTrue(text.contains("--env"))
        XCTAssertTrue(text.lowercased().contains("environment") || text.contains("--env"))

        func check(
            _ arguments: [String], command name: String, stdin: Data? = nil, environment: [String: String] = [:]
        ) async throws {
            let reply = try await run(harness, arguments, stdin: stdin, environment: environment)
            ControlJSONSchemaCheck.assertValid(reply.json, schema: envelope)
            let command = try XCTUnwrap(byName[name])
            if reply.ok {
                let schema = try XCTUnwrap(command["resultSchema"] as? [String: Any])
                ControlJSONSchemaCheck.assertValid(try XCTUnwrap(reply.json["result"]), schema: schema)
            } else {
                let schema = try XCTUnwrap(command["errorSchema"] as? [String: Any])
                ControlJSONSchemaCheck.assertValid(try XCTUnwrap(reply.json["error"]), schema: schema)
            }
        }

        try await check(["auth", "status"], command: "auth status")
        try await check(["auth", "status", "--nope"], command: "auth status")
        try await check(["auth", "set", "linux.sshUsername", "--stdin"], command: "auth set", stdin: Data("runner\n".utf8))
        try await check(["auth", "set", "linux.sshUsername"], command: "auth set")
        try await check(["auth", "clear", "linux.sshUsername"], command: "auth clear")
        try await check(["auth", "clear", "no-such-credential"], command: "auth clear")
    }
}
