import ControlProtocol
import Foundation
import XCTest

/// Shell completion, proven through the shipped `tartelet` binary.
@MainActor
final class CLICompletionHarnessTests: XCTestCase {
    private var rig: SlotRig?
    private var harness: CLIBinaryHarness?

    override func tearDown() async throws {
        rig?.stopServer()
        rig = nil
        harness = nil
        try await super.tearDown()
    }

    func testCompletionPrintsAScriptForZshBashAndFishAndExitsZero() async throws {
        let harness = try offlineHarness()
        for shell in ["zsh", "bash", "fish"] {
            let reply = try await harness.run(["completion", shell], socketPath: .some(nil))
            XCTAssertEqual(reply.exit, 0, "completion \(shell) exits 0: \(reply.stderr)")
            XCTAssertFalse(
                reply.stdoutText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                "completion \(shell) prints a script"
            )
            XCTAssertTrue(reply.stdoutText.contains("tartelet"), "completion \(shell) is a script for tartelet")
            XCTAssertTrue(
                looksLikeShellScript(reply.stdoutText, shell: shell),
                "completion \(shell) looks like a \(shell) script:\n\(reply.stdoutText.prefix(400))"
            )
        }
    }

    func testUnknownCompletionShellExitsTwoWithAUsageError() async throws {
        let harness = try offlineHarness()
        for arguments in [["completion", "powershell"], ["completion", "tcsh"], ["completion"]] {
            let reply = try await harness.run(arguments, socketPath: .some(nil))
            CLIEnvelope.assertValid(reply)
            XCTAssertEqual(reply.exit, 2, arguments.joined(separator: " "))
            XCTAssertEqual(reply.code, "usage", arguments.joined(separator: " "))
            XCTAssertFalse(reply.stderr.isEmpty, "usage error is also written to stderr")
        }
    }

    func testCompletionScriptsOfferEverySchemaCommandAndFlag() async throws {
        let harness = try offlineHarness()
        let schema = try await harness.run(["schema"], socketPath: .some(nil))
        CLIEnvelope.assertValid(schema)
        XCTAssertEqual(schema.exit, 0)
        let commands = try XCTUnwrap(schema.result["commands"] as? [[String: Any]])
        XCTAssertFalse(commands.isEmpty)

        for shell in ["zsh", "bash", "fish"] {
            let reply = try await harness.run(["completion", shell], socketPath: .some(nil))
            XCTAssertEqual(reply.exit, 0, shell)
            try assertScript(reply.stdoutText, shell: shell, lists: commands)
        }

        try await assertShellOffersSchema(harness, commands: commands, shell: "bash")
        try await assertShellOffersSchema(harness, commands: commands, shell: "zsh")
    }

    func testCompletionWorksWhenNoAppIsRunning() async throws {
        let binary = try CLIBinaryHarness.requireBinary()
        let missing = "/tmp/tt-cli-missing-\(UUID().uuidString.prefix(8)).sock"
        let harness = CLIBinaryHarness(binary: binary, socketPath: missing)

        let printed = try await harness.run(["completion", "zsh"])
        XCTAssertEqual(printed.exit, 0)
        XCTAssertTrue(printed.stdoutText.contains("tartelet"))

        let unset = try await harness.run(["completion", "bash"], socketPath: .some(nil))
        XCTAssertEqual(unset.exit, 0)
        XCTAssertTrue(unset.stdoutText.contains("complete"))

        let commands = try await CLICompletionDriver.bashOffers(
            harness: harness, words: ["tartelet", ""], socketPath: missing
        )
        XCTAssertTrue(commands.contains("status"), "commands complete with no app; got \(commands)")
        XCTAssertTrue(commands.contains("completion"), "completion itself completes with no app; got \(commands)")

        let names = try await CLICompletionDriver.bashOffers(
            harness: harness, words: ["tartelet", "vm", "start", ""], socketPath: missing
        )
        XCTAssertFalse(names.contains("ci-mac"), "manual VM names need the app; got \(names)")
    }

    func testSchemaAndHelpListCompletion() async throws {
        let harness = try offlineHarness()
        let schema = try await harness.run(["schema"], socketPath: .some(nil))
        CLIEnvelope.assertValid(schema)
        let commands = try XCTUnwrap(schema.result["commands"] as? [[String: Any]])
        let names = Set(commands.compactMap { ($0["words"] as? [String])?.joined(separator: " ") })
        XCTAssertTrue(names.contains("completion"), "schema lists completion")

        let completion = try XCTUnwrap(commands.first { ($0["words"] as? [String]) == ["completion"] })
        XCTAssertEqual(completion["arguments"] as? [String], ["SHELL"])
        XCTAssertEqual(completion["answeredLocally"] as? Bool, true)

        let help = try await harness.run(["help"], socketPath: .some(nil))
        CLIEnvelope.assertValid(help)
        let listed = (help.result["commands"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }
        XCTAssertTrue(listed.contains("completion"), "help lists completion")
        let text = help.result["text"] as? String ?? ""
        XCTAssertTrue(text.contains("completion"), "help text lists completion")
    }

    func testCompletionOffersKnownNamesWhenTheAppIsRunning() async throws {
        let (rig, harness) = try await started()
        try await rig.standardSetup()
        let binary = harness.binary.path

        let machines = try await CLICompletionDriver.bashOffers(
            harness: harness, words: [binary, "vm", "start", ""], socketPath: rig.socket
        )
        XCTAssertTrue(machines.contains("ci-mac"), "vm start completes a manual VM name; got \(machines)")
        XCTAssertTrue(machines.contains("qa-1"), "vm start completes a launcher VM name; got \(machines)")

        let roles = try await CLICompletionDriver.bashOffers(
            harness: harness, words: [binary, "slots", "role", "remove", ""], socketPath: rig.socket
        )
        XCTAssertTrue(roles.contains("qa-1"), "slots role remove completes a role name; got \(roles)")

        let presets = try await CLICompletionDriver.bashOffers(
            harness: harness, words: [binary, "slots", "use", ""], socketPath: rig.socket
        )
        XCTAssertTrue(presets.contains("two-runners"), "slots use completes a preset name; got \(presets)")

        let holders = try await CLICompletionDriver.bashOffers(
            harness: harness, words: [binary, "slots", "switch", ""], socketPath: rig.socket
        )
        XCTAssertTrue(holders.contains("pool"), "slots switch completes pool; got \(holders)")
        XCTAssertTrue(holders.contains("off"), "slots switch completes off; got \(holders)")
        XCTAssertTrue(holders.contains("qa-1"), "slots switch completes a role; got \(holders)")

        let shells = try await CLICompletionDriver.bashOffers(
            harness: harness, words: [binary, "completion", ""], socketPath: rig.socket
        )
        XCTAssertEqual(Set(shells), ["zsh", "bash", "fish"], "completion offers the three shells; got \(shells)")
    }

    func testFishCompletionDoesNotOfferSubcommandsAtArgumentPositions() async throws {
        let harness = try offlineHarness()
        let leakedVmWords = ["exec", "list", "prune", "start", "stop"]
        let leakedSlotsWords = ["add", "cancel", "drain", "remove", "roles", "set", "switch", "use"]

        let start = try await CLICompletionDriver.fishOffers(harness: harness, line: "tartelet vm start ")
        XCTAssertTrue(
            Set(start).isDisjoint(with: leakedVmWords),
            "fish vm start must not offer vm subcommands at the name position; got \(start)"
        )

        let remove = try await CLICompletionDriver.fishOffers(harness: harness, line: "tartelet slots role remove ")
        XCTAssertTrue(
            Set(remove).isDisjoint(with: leakedSlotsWords),
            "fish slots role remove must not offer slots subcommands at the name position; got \(remove)"
        )

        let host = try await CLICompletionDriver.fishOffers(harness: harness, line: "tartelet vm exec qa-1 --host ")
        XCTAssertTrue(
            Set(host).isDisjoint(with: leakedVmWords),
            "fish --host must not offer vm subcommands at the host-name position; got \(host)"
        )

        let (rig, running) = try await started()
        try await rig.standardSetup()
        let names = try await CLICompletionDriver.fishOffers(
            harness: running, line: "tartelet vm start ", socketPath: rig.socket
        )
        XCTAssertTrue(names.contains("ci-mac"), "fish vm start completes a manual VM name; got \(names)")
        XCTAssertTrue(
            Set(names).isDisjoint(with: leakedVmWords),
            "fish vm start must not mix vm subcommands into name offers; got \(names)"
        )
    }

    private func offlineHarness() throws -> CLIBinaryHarness {
        let binary = try CLIBinaryHarness.requireBinary()
        let harness = CLIBinaryHarness(binary: binary, socketPath: nil)
        self.harness = harness
        return harness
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

    private func looksLikeShellScript(_ script: String, shell: String) -> Bool {
        switch shell {
        case "bash":
            return script.contains("complete") && (script.contains("_tartelet") || script.contains("COMPREPLY"))
        case "zsh":
            return script.contains("compdef") || script.contains("#compdef") || script.contains("compadd")
        case "fish":
            return script.contains("complete") && script.contains("-c tartelet")
        default:
            return false
        }
    }

    /// Completes every schema command word and flag through the real shell, so a comment in the script cannot hide a miss.
    private func assertShellOffersSchema(
        _ harness: CLIBinaryHarness, commands: [[String: Any]], shell: String
    ) async throws {
        func offered(_ words: [String]) async throws -> [String] {
            if shell == "zsh" {
                return try await CLICompletionDriver.zshOffers(harness: harness, words: words)
            }
            return try await CLICompletionDriver.bashOffers(harness: harness, words: words)
        }

        for command in commands {
            let words = try XCTUnwrap(command["words"] as? [String])
            let name = words.joined(separator: " ")
            for index in words.indices {
                let prefix = Array(words.prefix(index))
                let next = words[index]
                let choices = try await offered(["tartelet"] + prefix + [""])
                XCTAssertTrue(choices.contains(next), "\(shell) completion offers \(next) for \(name); got \(choices)")
            }
            let flags = (command["flags"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }
            guard !flags.isEmpty else {
                continue
            }
            let placeholders = (command["arguments"] as? [String] ?? []).map { _ in "placeholder" }
            let choices = try await offered(["tartelet"] + words + placeholders + ["-"])
            for flag in flags {
                XCTAssertTrue(choices.contains(flag), "\(shell) completion offers \(flag) of \(name); got \(choices)")
            }
        }
    }

    private func assertScript(_ script: String, shell: String, lists commands: [[String: Any]]) throws {
        for command in commands {
            let words = try XCTUnwrap(command["words"] as? [String])
            let name = words.joined(separator: " ")
            for word in words {
                XCTAssertTrue(script.contains(word), "\(shell) completion is missing \(word) from schema command \(name)")
            }
            for flag in command["flags"] as? [[String: Any]] ?? [] {
                let flagName = try XCTUnwrap(flag["name"] as? String)
                XCTAssertTrue(script.contains(flagName), "\(shell) completion is missing flag \(flagName) of \(name)")
            }
        }
    }
}
