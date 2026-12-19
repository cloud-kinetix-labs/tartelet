import ControlProtocol
import Foundation

/// One lifecycle or state-change line. `seq` is absent only on the `eventsTruncated` marker.
struct ControlEvent: Codable, Equatable, Sendable {
    var seq: Int?
    var type: String
    var timestamp: Date
    var data: [String: String]
    var oldestSeq: Int?

    static func truncated(oldestSeq: Int, at timestamp: Date) -> Self {
        Self(seq: nil, type: "eventsTruncated", timestamp: timestamp, data: [:], oldestSeq: oldestSeq)
    }
}

/// Bounded recent events, kept on disk so a restart can still replay them. Sequence numbers never go backwards.
@MainActor
public final class EventLog {
    static let fileName = "events.json"

    let retention: Int
    private let fileURL: URL?
    private let now: () -> Date
    private var nextSeq: Int
    private var events: [ControlEvent]
    private var listeners: [UUID: AsyncStream<ControlEvent>.Continuation] = [:]

    public init(directory: URL?, retention: Int = ControlCommands.eventRetention, now: @escaping () -> Date = Date.init) {
        self.retention = max(1, retention)
        fileURL = directory?.appending(path: Self.fileName)
        self.now = now
        if let fileURL, let loaded = Self.load(fileURL) {
            nextSeq = loaded.nextSeq
            events = loaded.events
        } else {
            nextSeq = 1
            events = []
        }
        trim()
    }

    var oldestSeq: Int? {
        events.first?.seq
    }

    var latestSeq: Int {
        nextSeq - 1
    }

    func retained() -> [ControlEvent] {
        events
    }

    @discardableResult
    func emit(type: String, data: [String: String] = [:], redactor: SecretRedactor) -> ControlEvent {
        let event = ControlEvent(seq: nextSeq, type: type, timestamp: now(), data: redactor.redact(data), oldestSeq: nil)
        nextSeq += 1
        events.append(event)
        trim()
        persist()
        for listener in listeners.values {
            listener.yield(event)
        }
        return event
    }

    func subscribe() -> AsyncStream<ControlEvent> {
        AsyncStream { continuation in
            let id = UUID()
            listeners[id] = continuation
            continuation.onTermination = { [weak self] _ in
                Task { @MainActor in
                    self?.listeners[id] = nil
                }
            }
        }
    }

    private func trim() {
        if events.count > retention {
            events.removeFirst(events.count - retention)
        }
    }

    private func persist() {
        guard let fileURL else {
            return
        }
        let snapshot = Snapshot(nextSeq: nextSeq, events: events)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        do {
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
            )
            try encoder.encode(snapshot).write(to: fileURL, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path(percentEncoded: false))
        } catch {
            // Recording must never block a pool or settings write.
        }
    }

    private static func load(_ fileURL: URL) -> Snapshot? {
        guard let data = try? Data(contentsOf: fileURL) else {
            return nil
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(Snapshot.self, from: data)
    }

    private struct Snapshot: Codable {
        var nextSeq: Int
        var events: [ControlEvent]
    }
}
