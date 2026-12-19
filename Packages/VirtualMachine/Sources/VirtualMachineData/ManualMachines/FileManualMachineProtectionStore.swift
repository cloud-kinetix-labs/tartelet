import Foundation
import VirtualMachineDomain

/// Keeps deletion-protection marks in one JSON file, apart from the manual VM list and launcher commands.
public struct FileManualMachineProtectionStore: ManualMachineProtectionStore {
    private let fileURL: URL

    public init(fileURL: URL) {
        self.fileURL = fileURL
    }

    public func load() throws -> Set<String> {
        guard FileManager.default.fileExists(atPath: fileURL.path(percentEncoded: false)) else {
            return []
        }
        return Set(try JSONDecoder().decode([String].self, from: Data(contentsOf: fileURL)))
    }

    public func save(_ names: Set<String>) throws {
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(names.sorted()).write(to: fileURL, options: .atomic)
    }
}
