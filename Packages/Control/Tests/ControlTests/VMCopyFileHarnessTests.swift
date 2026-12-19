import ControlProtocol
import Foundation
import VirtualMachineDomain
import VirtualMachineTestSupport
import XCTest

/// Copying files into and out of a manual or role VM through the shipped `tartelet` binary: `vm copy-file`.
@MainActor
final class VMCopyFileHarnessTests: XCTestCase {
    private var rig: SlotRig?
    private var harness: CLIBinaryHarness?
    private var scratch: URL?

    override func tearDown() async throws {
        rig?.world.stopPools()
        rig?.stopServer()
        rig = nil
        harness = nil
        if let scratch {
            try? FileManager.default.removeItem(at: scratch)
        }
        scratch = nil
        try await super.tearDown()
    }

    private func started() async throws -> (SlotRig, CLIBinaryHarness, URL) {
        let binary = try CLIBinaryHarness.requireBinary()
        let rig = try await SlotRig()
        rig.world.configurePoolsReady()
        rig.startServer()
        self.rig = rig
        let harness = CLIBinaryHarness(binary: binary, socketPath: rig.socket)
        self.harness = harness
        let scratch = FileManager.default.temporaryDirectory.appending(path: "tt-copy-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        self.scratch = scratch
        return (rig, harness, scratch)
    }

    private func run(
        _ harness: CLIBinaryHarness, _ arguments: [String], file: StaticString = #filePath, line: UInt = #line
    ) async throws -> CLIBinaryHarness.Reply {
        let reply = try await harness.run(arguments)
        CLIEnvelope.assertValid(reply, file: file, line: line)
        return reply
    }

    private func markRunning(_ rig: SlotRig, _ name: String) {
        rig.world.host.libraries[rig.world.selectedLibrary, default: [:]][name] = .running
        let id = ManualMachineID(library: rig.world.selectedLibrary, name: name)
        if !rig.world.host.running.contains(id) {
            rig.world.host.running.append(id)
        }
    }

    func testCopyFileToGuestCopiesAFileAndReportsDestinationAndBytes() async throws {
        let (rig, harness, scratch) = try await started()
        markRunning(rig, "ci-mac")
        let host = scratch.appending(path: "seed.txt")
        let payload = Data("qa-seed\n".utf8)
        try payload.write(to: host)

        let reply = try await run(
            harness, ["vm", "copy-file", "ci-mac", "--to-guest", host.path, "/Users/admin/seed.txt"]
        )
        XCTAssertEqual(reply.exit, 0, reply.stdoutText)
        XCTAssertEqual(reply.json["ok"] as? Bool, true)
        XCTAssertEqual(reply.result["vm"] as? String, "ci-mac")
        XCTAssertEqual(reply.result["destination"] as? String, "/Users/admin/seed.txt")
        XCTAssertEqual(reply.result["bytesCopied"] as? Int, payload.count)
        XCTAssertEqual(rig.world.host.guestFile(machine: "ci-mac", path: "/Users/admin/seed.txt"), payload)
        XCTAssertTrue(rig.world.host.launched.isEmpty, "vm copy-file never starts a VM")
        XCTAssertTrue(rig.world.host.copyRequests.last?.request.overwrite == false)
    }

    func testCopyFileToGuestCopiesAFolderAndReportsBytes() async throws {
        let (rig, harness, scratch) = try await started()
        markRunning(rig, "ci-mac")
        let folder = scratch.appending(path: "bundle")
        try FileManager.default.createDirectory(at: folder.appending(path: "nested"), withIntermediateDirectories: true)
        try Data("one".utf8).write(to: folder.appending(path: "a.txt"))
        try Data("two-two".utf8).write(to: folder.appending(path: "nested/b.txt"))

        let reply = try await run(
            harness, ["vm", "copy-file", "ci-mac", "--to-guest", folder.path, "/Users/admin/bundle"]
        )
        XCTAssertEqual(reply.exit, 0, reply.stdoutText)
        XCTAssertEqual(reply.result["destination"] as? String, "/Users/admin/bundle")
        XCTAssertEqual(reply.result["bytesCopied"] as? Int, 10)
        XCTAssertEqual(rig.world.host.guestFile(machine: "ci-mac", path: "/Users/admin/bundle/a.txt"), Data("one".utf8))
        XCTAssertEqual(
            rig.world.host.guestFile(machine: "ci-mac", path: "/Users/admin/bundle/nested/b.txt"), Data("two-two".utf8)
        )
    }

    func testCopyFileFromGuestCopiesAFileAndAFolderOut() async throws {
        let (rig, harness, scratch) = try await started()
        markRunning(rig, "ci-mac")
        rig.world.host.seedGuestFile(machine: "ci-mac", path: "/var/tmp/result.txt", data: Data("done\n".utf8))
        rig.world.host.seedGuestFile(machine: "ci-mac", path: "/var/tmp/out/a.txt", data: Data("aa".utf8))
        rig.world.host.seedGuestFile(machine: "ci-mac", path: "/var/tmp/out/b.txt", data: Data("bbb".utf8))

        let fileHost = scratch.appending(path: "result.txt")
        let fileReply = try await run(
            harness, ["vm", "copy-file", "ci-mac", "--from-guest", "/var/tmp/result.txt", fileHost.path]
        )
        XCTAssertEqual(fileReply.exit, 0, fileReply.stdoutText)
        XCTAssertEqual(fileReply.result["destination"] as? String, fileHost.path)
        XCTAssertEqual(fileReply.result["bytesCopied"] as? Int, 5)
        XCTAssertEqual(try Data(contentsOf: fileHost), Data("done\n".utf8))

        let folderHost = scratch.appending(path: "out")
        let folderReply = try await run(
            harness, ["vm", "copy-file", "ci-mac", "--from-guest", "/var/tmp/out", folderHost.path]
        )
        XCTAssertEqual(folderReply.exit, 0, folderReply.stdoutText)
        XCTAssertEqual(folderReply.result["destination"] as? String, folderHost.path)
        XCTAssertEqual(folderReply.result["bytesCopied"] as? Int, 5)
        XCTAssertEqual(try Data(contentsOf: folderHost.appending(path: "a.txt")), Data("aa".utf8))
        XCTAssertEqual(try Data(contentsOf: folderHost.appending(path: "b.txt")), Data("bbb".utf8))
        XCTAssertTrue(rig.world.host.launched.isEmpty)
    }

    func testARelativeHostPathIsResolvedEvenWhenTheGuestPathIsTheSameText() async throws {
        let (rig, harness, scratch) = try await started()
        markRunning(rig, "ci-mac")
        rig.world.host.seedGuestFile(machine: "ci-mac", path: "out.txt", data: Data("relative".utf8))
        let previous = FileManager.default.currentDirectoryPath
        XCTAssertTrue(FileManager.default.changeCurrentDirectoryPath(scratch.path))
        defer { FileManager.default.changeCurrentDirectoryPath(previous) }

        let reply = try await run(harness, ["vm", "copy-file", "ci-mac", "out.txt", "--from-guest", "out.txt"])
        XCTAssertEqual(reply.exit, 0, reply.stdoutText)
        let destination = try XCTUnwrap(reply.result["destination"] as? String)
        XCTAssertTrue(
            destination.hasPrefix("/") && destination.hasSuffix("/\(scratch.lastPathComponent)/out.txt"),
            "the host path became the caller's, not the guest's: \(destination)"
        )
    }

    func testCopyFileWorksOnASlotsRoleVMIncludingALauncherRole() async throws {
        let (rig, harness, scratch) = try await started()
        try await rig.standardSetup()
        markRunning(rig, "ci-mac")
        let host = scratch.appending(path: "role.txt")
        try Data("role".utf8).write(to: host)

        let role = try await run(harness, ["vm", "copy-file", "ci-mac", "--to-guest", host.path, "/tmp/role.txt"])
        XCTAssertEqual(role.exit, 0, role.stdoutText)
        XCTAssertEqual(role.result["vm"] as? String, "ci-mac")
        XCTAssertEqual(rig.world.host.guestFile(machine: "ci-mac", path: "/tmp/role.txt"), Data("role".utf8))

        rig.qa.status = "running (pid 7)"
        markRunning(rig, "qa-1")
        let launcher = try await run(harness, ["vm", "copy-file", "qa-1", "--to-guest", host.path, "/tmp/qa.txt"])
        XCTAssertEqual(launcher.exit, 0, launcher.stdoutText)
        XCTAssertEqual(launcher.result["vm"] as? String, "qa-1")
        XCTAssertEqual(rig.world.host.copyRequests.last?.id, ManualMachineID(library: rig.world.selectedLibrary, name: "qa-1"))
        XCTAssertTrue(rig.world.host.launched.isEmpty)
        XCTAssertTrue(rig.world.launcher.ran.allSatisfy { !$0.contains(" up") }, "copy-file does not start a launcher VM")
    }

    func testExistingDestinationIsRefusedUnlessOverwriteAndNothingChanges() async throws {
        let (rig, harness, scratch) = try await started()
        markRunning(rig, "ci-mac")
        let host = scratch.appending(path: "fresh.txt")
        try Data("fresh".utf8).write(to: host)
        rig.world.host.seedGuestFile(machine: "ci-mac", path: "/tmp/keep.txt", data: Data("keep".utf8))

        let refusedGuest = try await run(
            harness, ["vm", "copy-file", "ci-mac", "--to-guest", host.path, "/tmp/keep.txt"]
        )
        XCTAssertEqual(refusedGuest.exit, 1, refusedGuest.stdoutText)
        XCTAssertEqual(refusedGuest.code, "destinationExists")
        XCTAssertEqual(rig.world.host.guestFile(machine: "ci-mac", path: "/tmp/keep.txt"), Data("keep".utf8))

        let overwritten = try await run(
            harness, ["vm", "copy-file", "ci-mac", "--to-guest", host.path, "/tmp/keep.txt", "--overwrite"]
        )
        XCTAssertEqual(overwritten.exit, 0, overwritten.stdoutText)
        XCTAssertEqual(rig.world.host.guestFile(machine: "ci-mac", path: "/tmp/keep.txt"), Data("fresh".utf8))

        let existingHost = scratch.appending(path: "already.txt")
        try Data("old-host".utf8).write(to: existingHost)
        rig.world.host.seedGuestFile(machine: "ci-mac", path: "/tmp/keep.txt", data: Data("from-guest".utf8))
        let refusedHost = try await run(
            harness, ["vm", "copy-file", "ci-mac", "--from-guest", "/tmp/keep.txt", existingHost.path]
        )
        XCTAssertEqual(refusedHost.exit, 1, refusedHost.stdoutText)
        XCTAssertEqual(refusedHost.code, "destinationExists")
        XCTAssertEqual(try Data(contentsOf: existingHost), Data("old-host".utf8))

        let replaced = try await run(
            harness, ["vm", "copy-file", "ci-mac", "--from-guest", "/tmp/keep.txt", existingHost.path, "--overwrite"]
        )
        XCTAssertEqual(replaced.exit, 0, replaced.stdoutText)
        XCTAssertEqual(try Data(contentsOf: existingHost), Data("from-guest".utf8))
    }

    func testBothOrNeitherDirectionFlagsExitTwo() async throws {
        let (rig, harness, scratch) = try await started()
        markRunning(rig, "ci-mac")
        let host = scratch.appending(path: "seed.txt")
        try Data("x".utf8).write(to: host)

        for arguments in [
            ["vm", "copy-file", "ci-mac", host.path, "/tmp/x"],
            ["vm", "copy-file", "ci-mac", "--to-guest", host.path, "--from-guest", "/tmp/x", host.path],
            ["vm", "copy-file", "ci-mac", "--to-guest", host.path],
            ["vm", "copy-file", "ci-mac"]
        ] {
            let reply = try await run(harness, arguments)
            XCTAssertEqual(reply.exit, 2, arguments.joined(separator: " ") + " " + reply.stdoutText)
            XCTAssertEqual(reply.code, "usage")
        }
        XCTAssertTrue(rig.world.host.copyRequests.isEmpty, "a usage error copies nothing")
    }

    func testStoppedVMAndEphemeralRunnerGuestAreRefused() async throws {
        let (rig, harness, scratch) = try await started()
        let host = scratch.appending(path: "seed.txt")
        try Data("x".utf8).write(to: host)
        XCTAssertEqual(rig.world.host.libraries[rig.world.selectedLibrary]?["ci-mac"], .stopped)

        let stopped = try await run(harness, ["vm", "copy-file", "ci-mac", "--to-guest", host.path, "/tmp/x"])
        XCTAssertEqual(stopped.exit, 1, stopped.stdoutText)
        XCTAssertEqual(stopped.code, "notRunning")
        XCTAssertEqual(rig.world.host.libraries[rig.world.selectedLibrary]?["ci-mac"], .stopped)
        XCTAssertTrue(rig.world.host.launched.isEmpty)
        XCTAssertTrue(rig.world.host.copyRequests.isEmpty, "nothing is copied into a stopped VM")

        let clone = "mac-template-1"
        rig.world.host.libraries[rig.world.selectedLibrary, default: [:]][clone] = .running
        rig.world.host.running.append(ManualMachineID(library: rig.world.selectedLibrary, name: clone))
        let pool = try await run(harness, ["vm", "copy-file", clone, "--to-guest", host.path, "/tmp/x"])
        XCTAssertEqual(pool.exit, 1, pool.stdoutText)
        XCTAssertEqual(pool.code, "poolGuest")
        let message = pool.error?["message"] as? String ?? ""
        XCTAssertTrue(message.contains(clone), message)
        XCTAssertTrue(rig.world.host.copyRequests.isEmpty, "nothing is copied into a pool guest")

        let linux = "linux-template-1"
        rig.world.host.libraries[rig.world.selectedLibrary, default: [:]][linux] = .running
        let linuxReply = try await run(harness, ["vm", "copy-file", linux, "--from-guest", "/tmp/x", host.path])
        XCTAssertEqual(linuxReply.exit, 1, linuxReply.stdoutText)
        XCTAssertEqual(linuxReply.code, "poolGuest")
        XCTAssertTrue(rig.world.host.copyRequests.isEmpty)
    }

    func testMissingSourceReturnsAStructuredErrorAndADeterministicExit() async throws {
        let (rig, harness, scratch) = try await started()
        markRunning(rig, "ci-mac")
        let missingHost = scratch.appending(path: "no-such-source.txt")
        let hostDest = scratch.appending(path: "collected.txt")

        let missingTo = try await run(
            harness, ["vm", "copy-file", "ci-mac", "--to-guest", missingHost.path, "/tmp/x"]
        )
        XCTAssertEqual(missingTo.exit, 1, missingTo.stdoutText)
        XCTAssertEqual(missingTo.code, "missingSource")
        XCTAssertNil(rig.world.host.guestFile(machine: "ci-mac", path: "/tmp/x"))

        let missingFrom = try await run(
            harness, ["vm", "copy-file", "ci-mac", "--from-guest", "/tmp/no-such", hostDest.path]
        )
        XCTAssertEqual(missingFrom.exit, 1, missingFrom.stdoutText)
        XCTAssertEqual(missingFrom.code, "missingSource")
        XCTAssertFalse(FileManager.default.fileExists(atPath: hostDest.path), "a missing source writes nothing")
    }

    func testNoRunningAppExitsSixtyNineAndProcessExitMatchesTheEnvelope() async throws {
        let binary = try CLIBinaryHarness.requireBinary()
        let missing = CLIBinaryHarness(binary: binary, socketPath: "/tmp/tt-cli-missing-\(UUID().uuidString.prefix(8)).sock")
        let reply = try await missing.run(["vm", "copy-file", "ci-mac", "--to-guest", "/tmp/a", "/tmp/b"])
        CLIEnvelope.assertValid(reply)
        XCTAssertEqual(reply.exit, 69)
        XCTAssertEqual(reply.code, "not-running")
    }

    func testRepliesMatchTheSchemasTheCommandReportsAndMCPExposesTheSameTool() async throws {
        let (rig, harness, scratch) = try await started()
        markRunning(rig, "ci-mac")
        let host = scratch.appending(path: "schema.txt")
        try Data("schema".utf8).write(to: host)

        let schemaReply = try await run(harness, ["schema"])
        let commands = try XCTUnwrap(schemaReply.result["commands"] as? [[String: Any]])
        let envelope = try XCTUnwrap(schemaReply.result["envelope"] as? [String: Any])
        let command = try XCTUnwrap(commands.first { ($0["words"] as? [String]) == ["vm", "copy-file"] })
        let flags = (command["flags"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }
        XCTAssertEqual(Set(flags), ["--to-guest", "--from-guest", "--overwrite"])
        XCTAssertEqual(command["writes"] as? Bool, true)
        XCTAssertEqual(command["trailingArguments"] as? [String], ["PATH"])
        let listed = Set((command["errors"] as? [[String: Any]] ?? []).compactMap { $0["code"] as? String })
        let raised = Set(GuestCopyError.Code.allCases.map(\.rawValue) + ["readOnly"])
        XCTAssertEqual(listed, raised, "the schema lists exactly the codes the app and the command raise")
        XCTAssertTrue((command["errors"] as? [[String: Any]] ?? []).contains { $0["code"] as? String == "notFound" && $0["exit"] as? Int == 2 })
        XCTAssertNotNil(command["resultSchema"] as? [String: Any])
        XCTAssertNotNil(command["errorSchema"] as? [String: Any])

        func check(_ arguments: [String]) async throws -> CLIBinaryHarness.Reply {
            let reply = try await run(harness, arguments)
            ControlJSONSchemaCheck.assertValid(reply.json, schema: envelope)
            if reply.ok {
                let schema = try XCTUnwrap(command["resultSchema"] as? [String: Any])
                ControlJSONSchemaCheck.assertValid(try XCTUnwrap(reply.json["result"]), schema: schema)
            } else {
                let schema = try XCTUnwrap(command["errorSchema"] as? [String: Any])
                ControlJSONSchemaCheck.assertValid(try XCTUnwrap(reply.json["error"]), schema: schema)
            }
            return reply
        }

        let success = try await check(["vm", "copy-file", "ci-mac", "--to-guest", host.path, "/tmp/schema.txt"])
        XCTAssertEqual(success.exit, 0, success.stdoutText)
        _ = try await check(["vm", "copy-file", "ci-mac"])
        _ = try await check(["vm", "copy-file", "no-such-vm", "--to-guest", host.path, "/tmp/schema.txt"])
        _ = try await check(["vm", "copy-file", "mac-template-1", "--to-guest", host.path, "/tmp/schema.txt"])

        let mcp = MCPBinaryHarness(binary: harness.binary, socketPath: rig.socket)
        try await Self.offMain { try mcp.start() }
        defer { mcp.stop() }
        let tools = try await Self.offMain { try mcp.listTools() }
        let tool = try XCTUnwrap(tools.first { $0["name"] as? String == "vm_copy-file" })
        let input = try XCTUnwrap(tool["inputSchema"] as? [String: Any])
        let properties = try XCTUnwrap(input["properties"] as? [String: Any])
        XCTAssertNotNil(properties["name"])
        XCTAssertNotNil(properties["toGuest"])
        XCTAssertNotNil(properties["fromGuest"])
        XCTAssertNotNil(properties["overwrite"])
        XCTAssertNotNil(properties["path"])
        let call = try await Self.offMain {
            try mcp.call(
                "vm_copy-file",
                arguments: ["name": "ci-mac", "toGuest": host.path, "path": "/tmp/mcp.txt"]
            )
        }
        XCTAssertEqual(call.exit, 0, call.text)
        XCTAssertEqual(call.result["destination"] as? String, "/tmp/mcp.txt")
        XCTAssertEqual(call.result["bytesCopied"] as? Int, 6)
    }

    private static func offMain<T>(_ work: @escaping () throws -> T) async throws -> T {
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
}
