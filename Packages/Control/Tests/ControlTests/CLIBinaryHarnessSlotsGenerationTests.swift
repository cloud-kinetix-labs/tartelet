import ControlData
import ControlProtocol
import Foundation
import VirtualMachineData
import VirtualMachineDomain
import XCTest

/// `--if-generation` on slots writes, through the shipped `tartelet` binary.
@MainActor
final class CLIBinaryHarnessSlotsGenerationTests: XCTestCase {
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
        _ harness: CLIBinaryHarness, _ arguments: [String], file: StaticString = #filePath, line: UInt = #line
    ) async throws -> CLIBinaryHarness.Reply {
        let reply = try await harness.run(arguments)
        CLIEnvelope.assertValid(reply, file: file, line: line)
        return reply
    }

    func testSlotsMutationsHonourIfGenerationAndLeaveThePlanUnchangedOnConflict() async throws {
        let (_, harness) = try await started()
        try await prepareSlots(harness)

        for bad in ["--if-generation", "nope", "-1", "1.5"] {
            var arguments = ["slots", "set", "--pool", "1"]
            if bad == "--if-generation" {
                arguments.append(bad)
            } else {
                arguments += ["--if-generation", bad]
            }
            let usage = try await run(harness, arguments)
            XCTAssertEqual(usage.exit, 2, arguments.joined(separator: " "))
            XCTAssertEqual(usage.code, "usage", arguments.joined(separator: " "))
        }

        let before = try await run(harness, ["slots"])
        let generation = try XCTUnwrap((before.result["plan"] as? [String: Any])?["generation"] as? Int)
        XCTAssertEqual(generation, 1)

        let matched = try await run(harness, ["slots", "set", "--pool", "1", "--vm", "qa-1", "--if-generation", "1"])
        XCTAssertEqual(matched.exit, 0, matched.stdoutText)
        XCTAssertEqual((matched.result["plan"] as? [String: Any])?["generation"] as? Int, 2)

        let stale = try await run(harness, ["slots", "switch", "qa-1", "pool", "--if-generation", "1"])
        XCTAssertEqual(stale.exit, 1)
        XCTAssertEqual(stale.json["ok"] as? Bool, false)
        XCTAssertEqual(stale.code, "generationConflict")
        XCTAssertEqual(stale.error?["generation"] as? Int, 2)
        let unchanged = try await run(harness, ["slots"])
        XCTAssertEqual((unchanged.result["plan"] as? [String: Any])?["generation"] as? Int, 2)
        XCTAssertEqual((unchanged.result["plan"] as? [String: Any])?["pool"] as? Int, 1)
        XCTAssertEqual((unchanged.result["plan"] as? [String: Any])?["vms"] as? [String], ["qa-1"])

        let unguarded = try await run(harness, ["slots", "set", "--pool", "2"])
        XCTAssertEqual(unguarded.exit, 0, "without --if-generation a write still goes ahead")
        XCTAssertEqual((unguarded.result["plan"] as? [String: Any])?["generation"] as? Int, 3)

        for command in Self.guardedWrites(generation: 3) {
            let reply = try await run(harness, command.stale)
            XCTAssertEqual(reply.exit, 1, command.name)
            XCTAssertEqual(reply.code, "generationConflict", command.name)
            XCTAssertEqual(reply.error?["generation"] as? Int, 3, command.name)
        }
        let afterStale = try await run(harness, ["slots"])
        XCTAssertEqual((afterStale.result["plan"] as? [String: Any])?["generation"] as? Int, 3)
    }

    func testTwoConcurrentGuardedWritesLeaveExactlyOneWinner() async throws {
        let (_, harness) = try await started()
        try await prepareSlots(harness)

        async let first = harness.run(["slots", "set", "--pool", "1", "--vm", "qa-1", "--if-generation", "1"])
        async let second = harness.run(["slots", "drain", "--if-generation", "1"])
        let replies = try await [first, second]
        for reply in replies {
            CLIEnvelope.assertValid(reply)
        }
        let winners = replies.filter { $0.exit == 0 }
        let conflicts = replies.filter { $0.exit == 1 && $0.code == "generationConflict" }
        XCTAssertEqual(winners.count, 1, replies.map(\.stdoutText).joined(separator: "\n"))
        XCTAssertEqual(conflicts.count, 1, replies.map(\.stdoutText).joined(separator: "\n"))
        XCTAssertEqual(conflicts.first?.error?["generation"] as? Int, 2)
        let plan = try await run(harness, ["slots"])
        XCTAssertEqual((plan.result["plan"] as? [String: Any])?["generation"] as? Int, 2)
        XCTAssertEqual(
            (plan.result["plan"] as? [String: Any])?["pool"] as? Int,
            (winners.first?.result["plan"] as? [String: Any])?["pool"] as? Int
        )
    }

    func testARetriedGuardedWriteIsAConflictRatherThanASecondWrite() async throws {
        let (_, harness) = try await started()
        try await prepareSlots(harness)

        let first = try await run(harness, ["slots", "set", "--pool", "1", "--vm", "qa-1", "--if-generation", "1"])
        XCTAssertEqual(first.exit, 0)
        XCTAssertEqual((first.result["plan"] as? [String: Any])?["generation"] as? Int, 2)

        let retry = try await run(harness, ["slots", "set", "--pool", "1", "--vm", "qa-1", "--if-generation", "1"])
        XCTAssertEqual(retry.exit, 1)
        XCTAssertEqual(retry.code, "generationConflict")
        XCTAssertEqual(retry.error?["generation"] as? Int, 2)
        let plan = try await run(harness, ["slots"])
        XCTAssertEqual((plan.result["plan"] as? [String: Any])?["generation"] as? Int, 2, "the retry did not write again")
    }

    func testAGuardedWaitKeepsPendingExitThree() async throws {
        let (_, harness) = try await started()
        try await prepareSlots(harness)

        let pending = try await run(
            harness, ["slots", "use", "runner-plus-qa", "--if-generation", "1", "--wait", "1"]
        )
        XCTAssertEqual(pending.exit, 3, pending.stdoutText)
        XCTAssertEqual(pending.code, "stillPending")
        let plan = try await run(harness, ["slots"])
        XCTAssertEqual((plan.result["plan"] as? [String: Any])?["generation"] as? Int, 2, "the guarded wait still saved the plan")

        let staleWait = try await run(
            harness, ["slots", "use", "two-runners", "--if-generation", "1", "--wait", "1"]
        )
        XCTAssertEqual(staleWait.exit, 1)
        XCTAssertEqual(staleWait.code, "generationConflict")
        XCTAssertEqual(staleWait.error?["generation"] as? Int, 2)
        let unchanged = try await run(harness, ["slots"])
        XCTAssertEqual((unchanged.result["plan"] as? [String: Any])?["generation"] as? Int, 2)
    }

    private func prepareSlots(_ harness: CLIBinaryHarness) async throws {
        guard let rig else {
            return XCTFail("slots rig is not running")
        }
        rig.world.settings[pool: .macOS, \.virtualMachine] = .virtualMachine("mac-template")
        rig.world.settings[pool: .linux, \.virtualMachine] = .virtualMachine("linux-template")
        try rig.report(applied: 0, running: 0)
        for arguments in [
            ["slots", "role", "add", "qa-1", "--macos"],
            ["slots", "role", "add", "ci-mac"],
            ["slots", "preset", "save", "two-runners", "--pool", "2"],
            ["slots", "preset", "save", "runner-plus-qa", "--pool", "1", "--vm", "qa-1"],
            ["slots", "use", "two-runners"]
        ] {
            let reply = try await run(harness, arguments)
            XCTAssertEqual(reply.exit, 0, arguments.joined(separator: " "))
        }
    }

    private static func guardedWrites(generation: Int) -> [(name: String, stale: [String])] {
        let stale = String(generation - 1)
        return [
            ("slots set", ["slots", "set", "--pool", "0", "--if-generation", stale]),
            ("slots switch", ["slots", "switch", "pool", "off", "--if-generation", stale]),
            ("slots drain", ["slots", "drain", "--if-generation", stale]),
            ("slots use", ["slots", "use", "two-runners", "--if-generation", stale]),
            ("slots cancel", ["slots", "cancel", "--if-generation", stale]),
            ("slots role add", ["slots", "role", "add", "qa-1", "--macos", "--if-generation", stale]),
            ("slots role remove", ["slots", "role", "remove", "ci-mac", "--if-generation", stale]),
            ("slots role restart", ["slots", "role", "restart", "qa-1", "--on", "--if-generation", stale]),
            ("slots preset save", ["slots", "preset", "save", "solo", "--pool", "1", "--if-generation", stale]),
            ("slots preset remove", ["slots", "preset", "remove", "two-runners", "--if-generation", stale])
        ]
    }
}
