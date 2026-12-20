import Foundation
import HistoryDomain

/// Keeps the ledger in one JSON file, replaced atomically on every save. Only this host's account
/// can read it.
public actor FileJobHistoryStore: JobHistoryStore {
    private let fileURL: URL

    public init(fileURL: URL) {
        self.fileURL = fileURL
    }

    public func read() throws -> JobHistoryLedger? {
        guard FileManager.default.fileExists(atPath: fileURL.path(percentEncoded: false)) else {
            return nil
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(JobHistoryLedger.self, from: Data(contentsOf: fileURL))
    }

    public func load() throws -> JobHistoryLedger? {
        do {
            return try read()
        } catch {
            // History carries on with an empty ledger and saves over this file, so keep what could not be read.
            let unreadableURL = fileURL.deletingPathExtension().appendingPathExtension("unreadable").appendingPathExtension(fileURL.pathExtension)
            try? FileManager.default.removeItem(at: unreadableURL)
            try? FileManager.default.moveItem(at: fileURL, to: unreadableURL)
            throw error
        }
    }

    public func save(_ ledger: JobHistoryLedger) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        let directory = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try encoder.encode(ledger).write(to: fileURL, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path(percentEncoded: false))
    }
}
