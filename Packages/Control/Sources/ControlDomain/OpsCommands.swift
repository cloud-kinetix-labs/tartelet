import ControlProtocol
import Foundation
import GitHubDomain
import HistoryDomain
import SettingsDomain
import VirtualMachineDomain

/// `events`, `logs export`, `history import` and `allocation check|apply`.
@MainActor
struct OpsCommands<Store: SettingsStore> {
    let app: ControlAppInfo
    let settingsStore: Store
    let pools: VirtualMachinePools
    let manualMachines: ManualMachines
    let jobHistory: JobHistory
    let slots: SlotController?
    let eventLog: EventLog
    let logsDirectory: URL
    let bundleTemporaryDirectory: URL
    let readCapacity: @Sendable ([RunnerPool: String]) async throws -> HostCapacityReading
    let sshCredentialsStores: [RunnerPool: VirtualMachineSSHCredentialsStore]
    let gitHubCredentialsStore: GitHubCredentialsStore
    let maximumCounts: [RunnerPool: Int]
    let operations: OperationLog
    let status: () -> StatusProjection
    let history: () -> HistoryProjection
    let vmList: () async -> ManualMachinesProjection
    let capacity: () async -> Data

    var redactor: SecretRedactor {
        SecretRedactor(ssh: sshCredentialsStores, gitHub: gitHubCredentialsStore)
    }

    func handle(_ invocation: ControlInvocation) async -> Data {
        switch invocation.command.words {
        case ["logs", "export"]:
            return await exportLogs(invocation)
        case ["history", "import"]:
            return await importHistory(wait: invocation.counts["--wait"])
        case ["allocation", "check"]:
            return await allocationCheck()
        case ["allocation", "apply"]:
            return await allocationApply(dryRun: invocation.switches.contains("--dry-run"))
        default:
            return ControlJSON.failure(.usage, code: "usage", message: "\(invocation.command.name) is not answered by this app", app: app)
        }
    }

    /// `history import`, waiting for it to finish.
    func importHistoryNow() async -> Data {
        await importHistory(wait: nil)
    }

    /// `allocation apply --dry-run`: the counts the review would save, saving nothing.
    func allocationReview() async -> Data {
        await allocationApply(dryRun: true)
    }

    /// Streams NDJSON. Returns an envelope when the stream cannot start; nil when it ended cleanly.
    func streamEvents(_ invocation: ControlInvocation, write: (Data) -> Bool) async -> Data? {
        if invocation.counts["--since"] != nil, invocation.counts["--last"] != nil {
            return ControlJSON.failure(.usage, code: "usage", message: "events takes --since or --last, not both", app: app)
        }
        let types = Set(invocation.strings["--type"] ?? [])
        let countLimit = invocation.counts["--count"]
        let duration = invocation.counts["--duration"]
        var emitted = 0

        func matches(_ event: ControlEvent) -> Bool {
            types.isEmpty || types.contains(event.type)
        }

        func send(_ event: ControlEvent) -> Bool {
            write(Self.line(event))
        }

        var replayedThrough = eventLog.latestSeq
        if let since = invocation.counts["--since"] {
            if let oldest = eventLog.oldestSeq, since + 1 < oldest {
                guard send(.truncated(oldestSeq: oldest, at: Date())) else {
                    return nil
                }
            }
            for event in eventLog.retained() where (event.seq ?? 0) > since && matches(event) {
                guard send(event) else {
                    return nil
                }
                emitted += 1
                if let countLimit, emitted >= countLimit {
                    return nil
                }
            }
        } else if let last = invocation.counts["--last"] {
            let matching = eventLog.retained().filter(matches)
            for event in matching.suffix(last) {
                guard send(event) else {
                    return nil
                }
                emitted += 1
                if let countLimit, emitted >= countLimit {
                    return nil
                }
            }
        }

        if let countLimit, emitted >= countLimit {
            return nil
        }
        if duration == 0 {
            return nil
        }

        let deadline = duration.map { Date().addingTimeInterval(TimeInterval($0)) }
        while !Task.isCancelled {
            if let countLimit, emitted >= countLimit {
                break
            }
            if let deadline, Date() >= deadline {
                break
            }
            let fresh = eventLog.retained().filter { ($0.seq ?? 0) > replayedThrough }
            for event in fresh {
                replayedThrough = event.seq ?? replayedThrough
                guard matches(event) else {
                    continue
                }
                guard send(event) else {
                    return nil
                }
                emitted += 1
                if let countLimit, emitted >= countLimit {
                    return nil
                }
            }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return nil
    }
}

private extension OpsCommands {
    static func line(_ event: ControlEvent) -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return ((try? encoder.encode(event)) ?? Data("{}".utf8)) + Data("\n".utf8)
    }

    func exportLogs(_ invocation: ControlInvocation) async -> Data {
        let bundle = invocation.switches.contains("--bundle")
        let output = invocation.strings["--output"]?.first
        do {
            if bundle {
                let path = try await writeBundle(to: output)
                return reply(LogsExportProjection(destination: path, path: path, bytes: nil, logs: nil, entries: Self.bundleEntries))
            }
            let text = redactor.redact(try readLogs())
            if let output {
                try writeAtomically(Data(text.utf8), to: URL(fileURLWithPath: output))
                return reply(LogsExportProjection(destination: output, path: output, bytes: text.utf8.count, logs: nil, entries: nil))
            }
            return reply(LogsExportProjection(destination: "stdout", path: nil, bytes: text.utf8.count, logs: text, entries: nil))
        } catch {
            return ControlJSON.failure(.refused, code: "unwritable", message: error.localizedDescription, app: app)
        }
    }

    func importHistory(wait: Int?) async -> Data {
        let id = startHistoryImportIfNeeded()
        if let wait {
            let finished = await waitForHistoryImport(seconds: wait)
            if !finished {
                return ControlJSON.failure(
                    .pending, code: "stillPending",
                    message: "The history import is still running after \(wait) s. The app goes on with it; "
                        + "`tartelet tasks status \(id)` shows how it ended.",
                    id: id, app: app
                )
            }
        } else {
            _ = await operations.historyImport?.value
        }
        return historyImportReply(id: id)
    }

    func startHistoryImportIfNeeded() -> String {
        if operations.historyImport != nil, operations.historyImportSummary == nil, let id = operations.historyImportID {
            return id
        }
        let operation = operations.start(kind: "history import")
        operations.historyImportID = operation.id
        operations.historyImportSummary = nil
        let history = jobHistory
        let operations = operations
        operations.historyImport = Task { @MainActor in
            await history.load()
            let summary = await history.importJobs()
            operations.historyImportSummary = summary
            let failed: Bool
            switch summary.outcome {
            case .complete, .partial:
                failed = false
            case .permissionNotGranted, .failed:
                failed = true
            }
            operations.finish(operation.id, outcome: failed ? OperationLog.failed : OperationLog.succeeded)
            return summary
        }
        return operation.id
    }

    func waitForHistoryImport(seconds: Int) async -> Bool {
        let deadline = ContinuousClock.now.advanced(by: .seconds(seconds))
        while operations.historyImportSummary == nil {
            if ContinuousClock.now >= deadline || Task.isCancelled {
                return false
            }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return true
    }

    func historyImportReply(id: String) -> Data {
        guard let summary = operations.historyImportSummary else {
            return ControlJSON.failure(.internalError, code: "internal", message: "The history import produced no summary.", app: app)
        }
        switch summary.outcome {
        case .permissionNotGranted:
            return ControlJSON.failure(
                .refused, code: "unauthorized",
                message: "GitHub did not authorize reading Actions history.",
                app: app
            )
        case let .failed(reason):
            return ControlJSON.failure(.refused, code: "unreachable", message: reason, app: app)
        case .complete, .partial:
            return reply(HistoryImportProjection(
                added: summary.added, updated: summary.updated, jobs: summary.jobs, state: summary.state, id: id
            ))
        }
    }

    func allocationCheck() async -> Data {
        do {
            let review = try await reviewAllocation()
            return reply(review)
        } catch {
            return ControlJSON.failure(.refused, code: "unavailable", message: error.localizedDescription, app: app)
        }
    }

    func allocationApply(dryRun: Bool) async -> Data {
        do {
            let review = try await reviewAllocation()
            let current = RunnerMix(
                macOS: settingsStore[pool: .macOS, \.numberOfVirtualMachines],
                linux: settingsStore[pool: .linux, \.numberOfVirtualMachines]
            )
            guard let suggestion = review.suggestion else {
                return reply(AllocationApplyProjection(
                    dryRun: dryRun, changed: false, current: current, proposed: nil, saved: false, reasons: review.reasons
                ))
            }
            let proposed = RunnerMix(macOS: suggestion.proposed.macOS, linux: suggestion.proposed.linux)
            let changed = proposed != current
            if !dryRun, changed {
                settingsStore.useCounts([.macOS: proposed.macOS, .linux: proposed.linux])
                eventLog.emit(
                    type: "settingsChanged",
                    data: ["macOS.count": String(proposed.macOS), "linux.count": String(proposed.linux)],
                    redactor: redactor
                )
            }
            return reply(AllocationApplyProjection(
                dryRun: dryRun, changed: changed, current: current, proposed: proposed, saved: !dryRun && changed, reasons: review.reasons
            ))
        } catch {
            return ControlJSON.failure(.refused, code: "unavailable", message: error.localizedDescription, app: app)
        }
    }

    func reviewAllocation() async throws -> AllocationCheckProjection {
        await jobHistory.load()
        jobHistory.refreshReport()
        var templates: [RunnerPool: String] = [:]
        for pool in RunnerPool.allCases {
            if let name = settingsStore[pool: pool, \.virtualMachine].templateName {
                templates[pool] = name
            }
        }
        let reading = try await readCapacity(templates)
        let capacity = AllocationCapacity(
            policy: reading.policy, snapshot: reading.snapshot, templates: reading.templates, committed: reading.committed
        )
        let current = RunnerMix(
            macOS: settingsStore[pool: .macOS, \.numberOfVirtualMachines],
            linux: settingsStore[pool: .linux, \.numberOfVirtualMachines]
        )
        let limits = maximumCounts.mapValues { 0 ... $0 }
        let history = jobHistory.allocationHistory()
        let advice = AllocationAdvisor().advise(history, current: current, limits: limits, fit: capacity.fit)
        return AllocationCheckProjection(advice)
    }

    func readLogs() throws -> String {
        let manager = FileManager.default
        guard manager.fileExists(atPath: logsDirectory.path(percentEncoded: false)) else {
            return ""
        }
        let files = try manager.contentsOfDirectory(at: logsDirectory, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "txt" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        return try files.map { try String(contentsOf: $0, encoding: .utf8) }.joined()
    }

    static var bundleEntries: [String] {
        ["manifest.json", "logs.txt", "status.json", "slots.json", "capacity.json", "vm-list.json", "history.json", "events.ndjson"]
    }

    func writeBundle(to output: String?) async throws -> String {
        let destination = URL(fileURLWithPath: output ?? FileManager.default.currentDirectoryPath + "/tartelet-bundle.zip")
        let scratch = bundleTemporaryDirectory.appending(path: "tartelet-bundle-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }

        try redactor.redact(try readLogs()).write(to: scratch.appending(path: "logs.txt"), atomically: true, encoding: .utf8)
        try writeJSON(status(), to: scratch.appending(path: "status.json"))
        if let slots {
            try writeJSON(SlotsStatusProjection(try await slots.observe()), to: scratch.appending(path: "slots.json"))
        } else {
            try writeJSON(["available": false], to: scratch.appending(path: "slots.json"))
        }
        let capacityReply = await capacity()
        if let object = try JSONSerialization.jsonObject(with: capacityReply) as? [String: Any], let result = object["result"] {
            try writeJSONObject(result, to: scratch.appending(path: "capacity.json"))
        } else {
            try capacityReply.write(to: scratch.appending(path: "capacity.json"))
        }
        try writeJSON(await vmList(), to: scratch.appending(path: "vm-list.json"))
        try writeJSON(history(), to: scratch.appending(path: "history.json"))
        let events = eventLog.retained().map { event -> String in
            String(bytes: Self.line(event), encoding: .utf8) ?? ""
        }.joined()
        try redactor.redact(events).write(to: scratch.appending(path: "events.ndjson"), atomically: true, encoding: .utf8)
        try writeJSON(BundleManifest(entries: Self.bundleEntries), to: scratch.appending(path: "manifest.json"))

        for name in Self.bundleEntries {
            let url = scratch.appending(path: name)
            if let text = try? String(contentsOf: url, encoding: .utf8) {
                try redactor.redact(text).write(to: url, atomically: true, encoding: .utf8)
            }
        }

        let archive = bundleTemporaryDirectory.appending(path: "tartelet-bundle-\(UUID().uuidString).zip")
        defer { try? FileManager.default.removeItem(at: archive) }
        try zip(scratch, to: archive)
        do {
            try writeAtomically(try Data(contentsOf: archive), to: destination)
        } catch {
            try? FileManager.default.removeItem(at: destination)
            throw error
        }
        return destination.path(percentEncoded: false)
    }

    func zip(_ directory: URL, to archive: URL) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        process.arguments = ["-q", "-r", archive.path(percentEncoded: false), "."]
        process.currentDirectoryURL = directory
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw OpsWriteError.unwritable("The diagnostic bundle could not be archived.")
        }
    }

    func writeAtomically(_ data: Data, to destination: URL) throws {
        let folder = destination.deletingLastPathComponent()
        let temporary = folder.appending(path: ".\(destination.lastPathComponent).\(UUID().uuidString).tmp")
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try data.write(to: temporary, options: .atomic)
            if FileManager.default.fileExists(atPath: destination.path(percentEncoded: false)) {
                try FileManager.default.removeItem(at: destination)
            }
            try FileManager.default.moveItem(at: temporary, to: destination)
        } catch {
            try? FileManager.default.removeItem(at: temporary)
            try? FileManager.default.removeItem(at: destination)
            throw OpsWriteError.unwritable("The path \(destination.path(percentEncoded: false)) could not be written.")
        }
    }

    func writeJSON(_ value: some Encodable, to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(value).write(to: url, options: .atomic)
    }

    func writeJSONObject(_ value: Any, to url: URL) throws {
        let data = try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys])
        try data.write(to: url, options: .atomic)
    }

    func reply(_ result: some Encodable) -> Data {
        ControlJSON.line(ControlReply(app: app, result: result))
    }
}

enum OpsWriteError: LocalizedError {
    case unwritable(String)

    var errorDescription: String? {
        switch self {
        case let .unwritable(message):
            message
        }
    }
}

struct LogsExportProjection: Encodable {
    var destination: String
    var path: String?
    var bytes: Int?
    var logs: String?
    var entries: [String]?
}

struct HistoryImportProjection: Encodable {
    var added: Int
    var updated: Int
    var jobs: Int
    var state: String
    var id: String?
}

struct AllocationCheckProjection: Encodable {
    struct Mix: Encodable {
        var macOS: Int
        var linux: Int

        init(_ mix: RunnerMix) {
            macOS = mix.macOS
            linux = mix.linux
        }
    }

    struct Suggestion: Encodable {
        var proposed: Mix
        var currentTotalWait: TimeInterval
        var proposedTotalWait: TimeInterval
    }

    var current: Mix
    var suggestion: Suggestion?
    var reasons: [String]
    var comparisons: [Comparison]
    var assumedAlwaysAvailable: Bool

    init(_ advice: AllocationAdvice) {
        current = Mix(advice.current)
        suggestion = advice.suggestion.map {
            Suggestion(proposed: Mix($0.proposed), currentTotalWait: $0.currentTotalWait, proposedTotalWait: $0.proposedTotalWait)
        }
        reasons = advice.reasons.map { String(describing: $0) }
        comparisons = advice.comparisons.map {
            Comparison(pool: $0.pool.rawValue, window: $0.window.rawValue, jobs: $0.jobs)
        }
        assumedAlwaysAvailable = advice.assumedAlwaysAvailable
    }

    struct Comparison: Encodable {
        var pool: String
        var window: String
        var jobs: Int
    }
}

struct AllocationApplyProjection: Encodable {
    var dryRun: Bool
    var changed: Bool
    var current: AllocationCheckProjection.Mix
    var proposed: AllocationCheckProjection.Mix?
    var saved: Bool
    var reasons: [String]

    init(
        dryRun: Bool, changed: Bool, current: RunnerMix, proposed: RunnerMix?, saved: Bool, reasons: [String]
    ) {
        self.dryRun = dryRun
        self.changed = changed
        self.current = AllocationCheckProjection.Mix(current)
        self.proposed = proposed.map(AllocationCheckProjection.Mix.init)
        self.saved = saved
        self.reasons = reasons
    }
}

struct BundleManifest: Encodable {
    var entries: [String]
}

extension AllocationCheckProjection.Mix: Equatable {}
