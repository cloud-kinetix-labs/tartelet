import ControlProtocol
import Foundation
import VirtualMachineDomain
import XCTest

/// What the VM layout harness tests share: a served Mac with the old names, the shipped helper, and replies checked
/// against the schema `tartelet schema` publishes.
@MainActor
class LayoutHarnessTestCase: XCTestCase {
    private var rig: SlotRig?

    override func tearDown() async throws {
        rig?.stopServer()
        rig = nil
        try await super.tearDown()
    }

    /// The control server answers on the main actor, as the app does, so a subprocess wait runs off it.
    static func offMain<T>(_ work: @escaping () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global().async {
                do {
                    continuation.resume(returning: try work())
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    func started() async throws -> (SlotRig, CLIBinaryHarness) {
        let binary = try CLIBinaryHarness.requireBinary()
        let rig = try await SlotRig()
        rig.startServer()
        self.rig = rig
        return (rig, CLIBinaryHarness(binary: binary, socketPath: rig.socket))
    }

    func run(
        _ harness: CLIBinaryHarness, _ arguments: [String], file: StaticString = #filePath, line: UInt = #line
    ) async throws -> CLIBinaryHarness.Reply {
        let reply = try await harness.run(arguments)
        CLIEnvelope.assertValid(reply, file: file, line: line)
        return reply
    }

    func assertMatchesResultSchema(
        _ harness: CLIBinaryHarness, _ reply: CLIBinaryHarness.Reply, command words: [String],
        file: StaticString = #filePath, line: UInt = #line
    ) async throws {
        let schema = try await harness.run(["schema"], socketPath: .some(nil))
        let commands = try XCTUnwrap(schema.result["commands"] as? [[String: Any]], file: file, line: line)
        let command = try XCTUnwrap(commands.first { $0["words"] as? [String] == words }, file: file, line: line)
        let resultSchema = try XCTUnwrap(command["resultSchema"] as? [String: Any], file: file, line: line)
        ControlJSONSchemaCheck.assertValid(reply.result, schema: resultSchema, file: file, line: line)
    }

    /// The Mac `images list` is tested on: pool templates, a runner clone, a role, a manual VM, a launcher VM and a spare.
    func seedOldNames(_ rig: SlotRig) async throws {
        let library = rig.world.selectedLibrary
        rig.world.settings[pool: .macOS, \.virtualMachine] = .virtualMachine("mac-template")
        rig.world.settings[pool: .linux, \.virtualMachine] = .virtualMachine("linux-template")
        try rig.report(applied: 0, running: 0)
        for name in ["mac-template", "linux-template"] {
            rig.world.host.libraries[library, default: [:]][name] = .stopped
        }
        rig.world.host.libraries[library, default: [:]]["mac-template-1"] = .running
        rig.world.host.running.append(ManualMachineID(library: library, name: "mac-template-1"))
        let mac = GuestSpec(os: .macOS, cpuCount: 3, memoryBytes: 4 << 30)
        let linux = GuestSpec(os: .linux, cpuCount: 2, memoryBytes: 4 << 30)
        for name in ["mac-template", "mac-template-1", "base", "ci-mac", "lab-2"] {
            rig.world.host.specs[name] = mac
        }
        for name in ["linux-template", "linux-1"] {
            rig.world.host.specs[name] = linux
        }
        let listed = try await rig.run("vm", "list")
        XCTAssertEqual(listed.exit, 0, "vm list records the other library so the layout read can see it")
        try await rig.standardSetup()
    }
}
