import ControlData
import ControlProtocol
import Darwin
import Foundation
import XCTest

/// What the `analytics diagnose` harness tests share: stores served from a temporary folder and schema-checked replies.
@MainActor
class DiagnoseHarnessTestCase: XCTestCase {
    static let types = [
        "vmRightSize", "poolRebalance", "timeOfDayShift", "redundantCI", "selectiveTests", "cacheKey", "preinstalledTemplate"
    ]
    var served: [HookServe] = []
    var folders: [URL] = []

    override func tearDown() async throws {
        for serve in served {
            serve.server.stop()
            unlink(serve.socket)
        }
        served = []
        for folder in folders {
            try? FileManager.default.removeItem(at: folder)
        }
        folders = []
        try await super.tearDown()
    }

    func folder() -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(path: "diagnose-\(UUID().uuidString)")
        folders.append(folder)
        return folder
    }

    /// Serves the stores in `folder` without starting telemetry, so nothing but a command can write there.
    func serve(_ folder: URL) async throws -> HookServe {
        let binary = try CLIBinaryHarness.requireBinary()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let world = World(historyDirectory: folder)
        world.configurePoolsReady()
        let socket = "/tmp/tt-dg-\(UUID().uuidString.prefix(8)).sock"
        let server = ControlServer(
            socketPath: socket, logger: SilentLogger(),
            stream: { request, write in await world.service.stream(request, write: write) },
            handle: { request in await world.service.handle(request) }
        )
        XCTAssertEqual(server.start(), .listening)
        let serve = HookServe(world: world, server: server, harness: CLIBinaryHarness(binary: binary, socketPath: socket), socket: socket)
        served.append(serve)
        return serve
    }

    func diagnose(
        _ serve: HookServe, _ extra: [String] = [], home: URL? = nil, file: StaticString = #filePath, line: UInt = #line
    ) async throws -> CLIBinaryHarness.Reply {
        var environment: [String: String] = [:]
        if let home {
            environment["HOME"] = home.path
        }
        let reply = try await serve.harness.run(["analytics", "diagnose"] + extra, environment: environment)
        CLIEnvelope.assertValid(reply, file: file, line: line)
        let command = try await diagnoseSchema(serve)
        let key = reply.ok ? "result" : "error"
        let schema = try XCTUnwrap(command["\(key)Schema"] as? [String: Any], file: file, line: line)
        let body: Any = reply.json[key] ?? NSNull()
        ControlJSONSchemaCheck.assertValid(body, schema: schema, file: file, line: line)
        return reply
    }

    func diagnoseSchema(_ serve: HookServe) async throws -> [String: Any] {
        let schema = try await serve.harness.run(["schema"])
        let commands = try XCTUnwrap(schema.result["commands"] as? [[String: Any]])
        return try XCTUnwrap(commands.first { ($0["words"] as? [String]) == ["analytics", "diagnose"] })
    }

    func recommendations(_ reply: CLIBinaryHarness.Reply) -> [[String: Any]] {
        reply.result["recommendations"] as? [[String: Any]] ?? []
    }

    func coverage(_ reply: CLIBinaryHarness.Reply) -> [String: [String: Any]] {
        let rows = reply.result["coverage"] as? [[String: Any]] ?? []
        return Dictionary(uniqueKeysWithValues: rows.compactMap { row in (row["type"] as? String).map { ($0, row) } })
    }

    func first(_ reply: CLIBinaryHarness.Reply, type: String) throws -> [String: Any] {
        try XCTUnwrap(recommendations(reply).first { $0["type"] as? String == type }, "no \(type) in \(reply.stdoutText)")
    }

    func number(_ value: Any?) -> Double? {
        (value as? NSNumber)?.doubleValue
    }

    /// Every regular file under `root` with its inode, modification time and bytes. An atomic rewrite with the same
    /// bytes still changes the inode, so a store that was saved again does not compare equal.
    func tree(_ root: URL) throws -> [String: StoredFile] {
        var files: [String: StoredFile] = [:]
        let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey])
        while let url = walker?.nextObject() as? URL {
            if (try url.resourceValues(forKeys: [.isRegularFileKey])).isRegularFile == true {
                let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
                files[url.path.replacingOccurrences(of: root.path, with: "")] = StoredFile(
                    inode: attributes[.systemFileNumber] as? Int ?? -1,
                    modified: attributes[.modificationDate] as? Date ?? .distantPast,
                    contents: try Data(contentsOf: url)
                )
            }
        }
        return files
    }
}

struct StoredFile: Equatable {
    var inode: Int
    var modified: Date
    var contents: Data
}
