import Foundation
import VirtualMachineDomain

/// The `Slots/` folder: `slots.json` (roles and presets) and `plan.json`, written atomically by the app alone, and
/// `external-pool.json`, written by the external pool and only read here.
public struct FileSlotStore: SlotStore {
    public static let planFile = "plan.json"
    public static let reportFile = "external-pool.json"
    public static let configFile = "slots.json"

    private let folder: URL

    public init(directory: URL) {
        folder = directory
    }

    public var directory: String {
        folder.path(percentEncoded: false)
    }

    public func loadConfig() throws -> SlotsConfig {
        try read(Self.configFile) ?? SlotsConfig()
    }

    public func saveConfig(_ config: SlotsConfig) throws {
        try write(config, to: Self.configFile)
    }

    public func loadPlan() throws -> SlotPlan? {
        try read(Self.planFile)
    }

    public func savePlan(_ plan: SlotPlan) throws {
        try write(plan, to: Self.planFile)
    }

    public func readReport() -> ExternalPoolReading {
        let url = folder.appending(path: Self.reportFile)
        guard FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) else {
            return .missing
        }
        do {
            let data = try Data(contentsOf: url)
            let schema = try Self.decoder.decode(SchemaOnly.self, from: data).schema
            guard schema == ExternalPoolReport.currentSchema else {
                return .unreadable("its schema is \(schema); this app reads \(ExternalPoolReport.currentSchema)")
            }
            return .report(try Self.decoder.decode(ExternalPoolReport.self, from: data))
        } catch {
            return .unreadable("\(Self.reportFile) is not a valid report: \(error.localizedDescription)")
        }
    }
}

private extension FileSlotStore {
    struct SchemaOnly: Decodable {
        var schema: Int
    }

    /// ISO 8601 with or without fractional seconds, as other tools write it.
    static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let text = try decoder.singleValueContainer().decode(String.self)
            let plain = ISO8601DateFormatter()
            let fractional = ISO8601DateFormatter()
            fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            guard let date = plain.date(from: text) ?? fractional.date(from: text) else {
                throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "\(text) is not an ISO 8601 date"))
            }
            return date
        }
        return decoder
    }()

    func read<Value: Decodable>(_ file: String) throws -> Value? {
        let url = folder.appending(path: file)
        guard FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) else {
            return nil
        }
        return try Self.decoder.decode(Value.self, from: Data(contentsOf: url))
    }

    func write(_ value: some Encodable, to file: String) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(value).write(to: folder.appending(path: file), options: .atomic)
    }
}
