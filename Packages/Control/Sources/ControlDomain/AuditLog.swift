import ControlProtocol
import Foundation

/// Who asked for a control-socket write.
struct AuditCaller: Codable, Equatable, Sendable {
    var pid: Int32
    var uid: UInt32
    var name: String

    static let unknown = Self(pid: 0, uid: 0, name: "unknown")

    init(pid: Int32, uid: UInt32, name: String) {
        self.pid = pid
        self.uid = uid
        self.name = name
    }

    init(_ caller: ControlCaller?) {
        if let caller {
            self.init(pid: caller.pid, uid: caller.uid, name: caller.name)
        } else {
            self = Self.unknown
        }
    }
}

struct AuditEvidence: Codable, Equatable, Sendable {
    var metric: String
    var value: Double
}

/// One recorded control-socket write, or one auto-tuning decision. Optional keys are left out when they do not apply.
struct AuditEntry: Codable, Equatable, Sendable {
    var timestamp: Date
    var command: String
    var arguments: [String]
    var caller: AuditCaller
    var outcome: String
    var errorCode: String?
    var generationBefore: Int?
    var generationAfter: Int?
    var reason: String?
    var detail: String?
    var evidence: [AuditEvidence]?

    enum CodingKeys: String, CodingKey {
        case timestamp, command, arguments, caller, outcome, errorCode, generationBefore, generationAfter, reason, detail, evidence
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(timestamp, forKey: .timestamp)
        try container.encode(command, forKey: .command)
        try container.encode(arguments, forKey: .arguments)
        try container.encode(caller, forKey: .caller)
        try container.encode(outcome, forKey: .outcome)
        try container.encodeIfPresent(errorCode, forKey: .errorCode)
        try container.encodeIfPresent(generationBefore, forKey: .generationBefore)
        try container.encodeIfPresent(generationAfter, forKey: .generationAfter)
        try container.encodeIfPresent(reason, forKey: .reason)
        try container.encodeIfPresent(detail, forKey: .detail)
        try container.encodeIfPresent(evidence, forKey: .evidence)
    }

    /// Flattened fields for the `audit` event type, whose `data` is a string map.
    var eventData: [String: String] {
        var data = [
            "command": command,
            "arguments": arguments.joined(separator: "\u{1f}"),
            "caller": caller.name,
            "callerPid": String(caller.pid),
            "callerUid": String(caller.uid),
            "outcome": outcome
        ]
        if let errorCode {
            data["errorCode"] = errorCode
        }
        if let generationBefore {
            data["generationBefore"] = String(generationBefore)
        }
        if let generationAfter {
            data["generationAfter"] = String(generationAfter)
        }
        if let reason {
            data["reason"] = reason
        }
        if let detail {
            data["detail"] = detail
        }
        return data
    }
}

/// Bounded write record, kept on disk so a restart still has it. Recording never blocks a write.
@MainActor
public final class AuditLog {
    static let fileName = "audit.json"

    let retention: Int
    private let fileURL: URL?
    private let now: () -> Date
    private var entries: [AuditEntry]

    public init(directory: URL?, retention: Int = ControlCommands.auditRetention, now: @escaping () -> Date = Date.init) {
        self.retention = max(1, retention)
        fileURL = directory?.appending(path: Self.fileName)
        self.now = now
        entries = fileURL.flatMap(Self.load) ?? []
        trim()
    }

    func retained() -> [AuditEntry] {
        entries
    }

    func query(last: Int?, since: Date?) -> [AuditEntry] {
        var matched = entries
        if let since {
            matched = matched.filter { $0.timestamp >= since }
        }
        if let last {
            matched = Array(matched.suffix(last))
        }
        return matched
    }

    @discardableResult
    func record(_ entry: AuditEntry, redactor: SecretRedactor) -> AuditEntry {
        var stored = entry
        stored.timestamp = now()
        stored.arguments = redactor.redact(entry.arguments)
        stored.caller.name = redactor.redact(entry.caller.name)
        entries.append(stored)
        trim()
        persist()
        return stored
    }

    private func trim() {
        if entries.count > retention {
            entries.removeFirst(entries.count - retention)
        }
    }

    private func persist() {
        guard let fileURL else {
            return
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        do {
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
            )
            try encoder.encode(Snapshot(entries: entries)).write(to: fileURL, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path(percentEncoded: false))
        } catch {
            // Recording must never block a pool, settings, or slots write.
        }
    }

    private static func load(_ fileURL: URL) -> [AuditEntry]? {
        guard let data = try? Data(contentsOf: fileURL) else {
            return nil
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(Snapshot.self, from: data).entries
    }

    private struct Snapshot: Codable {
        var entries: [AuditEntry]
    }
}

struct AuditProjection: Encodable {
    var entries: [AuditEntry]
    var retention: Int
}
