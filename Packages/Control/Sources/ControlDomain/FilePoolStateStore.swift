import Foundation
import VirtualMachineDomain

/// Which runner pools the operator last left started. Shutdown drain does not rewrite this.
struct PoolIntent: Codable, Equatable {
    var macOS: Bool
    var linux: Bool

    init(macOS: Bool = false, linux: Bool = false) {
        self.macOS = macOS
        self.linux = linux
    }

    subscript(_ pool: RunnerPool) -> Bool {
        get {
            switch pool {
            case .macOS:
                macOS
            case .linux:
                linux
            }
        }
        set {
            switch pool {
            case .macOS:
                macOS = newValue
            case .linux:
                linux = newValue
            }
        }
    }
}

/// Persists operator pool intent beside the slots plan so a login start can restore it.
final class FilePoolStateStore {
    private let fileURL: URL?
    private var memory = PoolIntent()

    init(fileURL: URL?) {
        self.fileURL = fileURL
        if let fileURL, let loaded = Self.load(fileURL) {
            memory = loaded
        }
    }

    func load() -> PoolIntent {
        memory
    }

    func save(_ intent: PoolIntent) {
        memory = intent
        guard let fileURL else {
            return
        }
        do {
            let folder = fileURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path(percentEncoded: false))
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(intent).write(to: fileURL, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path(percentEncoded: false))
        } catch {
            // A failed write leaves the in-memory intent in force for this run.
        }
    }

    private static func load(_ fileURL: URL) -> PoolIntent? {
        guard let data = try? Data(contentsOf: fileURL) else {
            return nil
        }
        return try? JSONDecoder().decode(PoolIntent.self, from: data)
    }
}
