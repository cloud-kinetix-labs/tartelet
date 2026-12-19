import Foundation
import Observation

public protocol TelemetryStore: Sendable {
    /// Nil when nothing has been saved yet.
    func load() async throws -> TelemetryLedger?
    func save(_ ledger: TelemetryLedger) async throws
}

/// Continuous resource samples kept beside job history. Recording never blocks a runner start.
@MainActor
@Observable
public final class ResourceTelemetry {
    public private(set) var storageProblem: String?

    @ObservationIgnored private var ledger: TelemetryLedger
    @ObservationIgnored private var isLoaded = false
    @ObservationIgnored private var loading: Task<Void, Never>?
    @ObservationIgnored private var saving: Task<Void, Never>?
    private let store: TelemetryStore
    private let now: () -> Date

    public init(host: String, store: TelemetryStore, now: @escaping () -> Date = Date.init) {
        self.store = store
        self.now = now
        ledger = TelemetryLedger(host: host)
    }

    public var host: String {
        ledger.host
    }

    public func load() async {
        if let loading {
            return await loading.value
        }
        let loading = Task { await readSavedLedger() }
        self.loading = loading
        await loading.value
    }

    public func record(_ sample: HostTelemetrySample) {
        ledger.record(sample)
        persist()
    }

    public func record(_ sample: JobTelemetrySample) {
        ledger.record(sample)
        persist()
    }

    public func relink(jobs: [JobRecord]) {
        ledger.relink(jobs: jobs)
        persist()
    }

    public func samples(for job: JobRecord) -> [JobTelemetrySample] {
        ledger.samples(for: job)
    }

    public func hostSamples(since start: Date, until end: Date = Date()) -> [HostTelemetrySample] {
        ledger.hostSamples(since: start, until: end)
    }

    public func snapshot() -> TelemetryLedger {
        ledger
    }
}

private extension ResourceTelemetry {
    func readSavedLedger() async {
        do {
            if let saved = try await store.load() {
                var merged = saved
                merged.host = ledger.host
                merged.hostSamples.append(contentsOf: ledger.hostSamples)
                merged.jobSamples.append(contentsOf: ledger.jobSamples)
                merged.hostSamples.sort { $0.date < $1.date }
                merged.jobSamples.sort { $0.date < $1.date }
                ledger = merged
            }
            storageProblem = nil
        } catch {
            storageProblem = "Saved telemetry could not be read: \(error.localizedDescription)"
        }
        isLoaded = true
        ledger.expire(now: now())
        persist()
    }

    func persist() {
        guard isLoaded else {
            return
        }
        let snapshot = ledger
        let previous = saving
        saving = Task { [store] in
            await previous?.value
            do {
                try await store.save(snapshot)
                await MainActor.run { self.clearSaveProblem() }
            } catch {
                let message = "Telemetry could not be saved: \(error.localizedDescription)"
                await MainActor.run { self.storageProblem = message }
            }
        }
    }

    func clearSaveProblem() {
        if storageProblem?.hasPrefix("Telemetry could not be saved") == true {
            storageProblem = nil
        }
    }
}
