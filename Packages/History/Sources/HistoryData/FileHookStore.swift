import Foundation
import HistoryDomain

/// Keeps hook reports in one JSON file beside job history, replaced atomically on every save.
public actor FileHookStore: HookTelemetryStore {
    private let fileURL: URL

    public init(fileURL: URL) {
        self.fileURL = fileURL
    }

    public func read() throws -> HookTelemetryLedger? {
        guard FileManager.default.fileExists(atPath: fileURL.path(percentEncoded: false)) else {
            return nil
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(HookTelemetryLedger.self, from: Data(contentsOf: fileURL))
    }

    public func load() throws -> HookTelemetryLedger? {
        do {
            return try read()
        } catch {
            let unreadableURL = fileURL.deletingPathExtension().appendingPathExtension("unreadable").appendingPathExtension(fileURL.pathExtension)
            try? FileManager.default.removeItem(at: unreadableURL)
            try? FileManager.default.moveItem(at: fileURL, to: unreadableURL)
            throw error
        }
    }

    public func save(_ ledger: HookTelemetryLedger) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        let directory = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try encoder.encode(ledger).write(to: fileURL, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path(percentEncoded: false))
    }
}
