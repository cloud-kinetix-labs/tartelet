import Foundation
import VirtualMachineDomain

/// Keeps manual machine references in one JSON file, apart from runner settings and job history.
public struct FileManualMachineStore: ManualMachineStore {
    private let fileURL: URL

    public init(fileURL: URL) {
        self.fileURL = fileURL
    }

    public func load() throws -> ManualMachineList {
        guard FileManager.default.fileExists(atPath: fileURL.path(percentEncoded: false)) else {
            return ManualMachineList()
        }
        return try JSONDecoder().decode(ManualMachineList.self, from: Data(contentsOf: fileURL))
    }

    public func save(_ list: ManualMachineList) throws {
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(list).write(to: fileURL, options: .atomic)
    }
}
