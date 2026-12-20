import ControlProtocol
import Foundation

/// Saved host hooks, one command per documented event type.
@MainActor
final class HookStore {
    static let fileName = "hooks.json"

    struct Record: Codable, Equatable {
        var event: String
        var command: String
        var lastResult: Result?
    }

    struct Result: Codable, Equatable {
        var exit: Int32
        var durationMs: Int
        var timedOut: Bool
        var output: String
        var finishedAt: Date
    }

    private let fileURL: URL?
    private var records: [String: Record]

    init(directory: URL?) {
        fileURL = directory?.appending(path: Self.fileName)
        if let fileURL, let loaded = Self.load(fileURL) {
            records = Dictionary(uniqueKeysWithValues: loaded.map { ($0.event, $0) })
        } else {
            records = [:]
        }
    }

    func list() -> [Record] {
        ControlCommands.hookEvents.compactMap { records[$0] }
    }

    func record(for event: String) -> Record? {
        records[event]
    }

    func set(event: String, command: String) throws {
        records[event] = Record(event: event, command: command, lastResult: records[event]?.lastResult)
        try persist()
    }

    /// True when a hook was present and is now gone.
    @discardableResult
    func remove(event: String) throws -> Bool {
        let existed = records.removeValue(forKey: event) != nil
        try persist()
        return existed
    }

    func saveResult(event: String, result: Result) {
        guard var record = records[event] else {
            return
        }
        record.lastResult = result
        records[event] = record
        try? persist()
    }

    private func persist() throws {
        guard let fileURL else {
            return
        }
        let folder = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(list()).write(to: fileURL, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path(percentEncoded: false))
    }

    private static func load(_ fileURL: URL) -> [Record]? {
        guard let data = try? Data(contentsOf: fileURL) else {
            return nil
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode([Record].self, from: data)
    }
}
