import Foundation
import HistoryDomain
import VirtualMachineDomain

/// Samples host and running runner VMs on a timer. Never waits on admission or a runner start.
@MainActor
public final class TelemetryRecorder {
    public static let defaultInterval: TimeInterval = TelemetryRetention.interval

    private let telemetry: ResourceTelemetry
    private let history: JobHistory
    private let sampler: ResourceSampler
    private let ingestHooks: (@MainActor () async -> Void)?
    private let flushHooks: (@MainActor () async -> Void)?
    private let interval: TimeInterval
    private let runningRunners: @MainActor () -> [(pool: RunnerPool, runner: String)]
    private var task: Task<Void, Never>?

    public init(
        telemetry: ResourceTelemetry,
        history: JobHistory,
        sampler: ResourceSampler,
        interval: TimeInterval = TelemetryRetention.interval,
        ingestHooks: (@MainActor () async -> Void)? = nil,
        flushHooks: (@MainActor () async -> Void)? = nil,
        runningRunners: @escaping @MainActor () -> [(pool: RunnerPool, runner: String)]
    ) {
        self.telemetry = telemetry
        self.history = history
        self.sampler = sampler
        self.interval = interval
        self.ingestHooks = ingestHooks
        self.flushHooks = flushHooks
        self.runningRunners = runningRunners
    }

    public func start() {
        guard task == nil else {
            return
        }
        task = Task { [weak self] in
            await self?.loop()
        }
    }

    public func stop() {
        task?.cancel()
        task = nil
    }

    /// Stops sampling, lets a sample already running finish, then waits for hook reports to reach the store.
    public func stopAndFlush() async {
        let running = task
        stop()
        await running?.value
        await flushHooks?()
    }

    /// One sample of the host and of every running runner VM. Used by the loop and by tests.
    public func sampleOnce() async {
        await telemetry.load()
        await history.load()
        let now = Date()
        let runners = runningRunners()
        let hostReading = await sampler.readHost()
        telemetry.record(HostTelemetrySample(
            date: now,
            host: telemetry.host,
            utilizationPercent: hostReading.utilizationPercent,
            idlePercent: hostReading.idlePercent,
            queueDepth: history.queuedJobCount,
            jobRunning: !runners.isEmpty,
            cpuPercent: hostReading.cpuPercent,
            memoryUsedBytes: hostReading.memoryUsedBytes,
            swapUsedBytes: hostReading.swapUsedBytes,
            diskReadBytes: hostReading.diskReadBytes,
            diskWriteBytes: hostReading.diskWriteBytes,
            networkRxBytes: hostReading.networkRxBytes,
            networkTxBytes: hostReading.networkTxBytes,
            outOfMemory: hostReading.outOfMemory
        ))
        for entry in runners {
            let reading = await sampler.readVM(runner: entry.runner, pool: entry.pool)
            let job = history.jobRunning(on: entry.runner, at: now)
            telemetry.record(JobTelemetrySample(
                date: now,
                host: telemetry.host,
                pool: entry.pool,
                runner: entry.runner,
                jobID: job?.jobID,
                cpuPercent: reading.cpuPercent,
                memoryUsedBytes: reading.memoryUsedBytes,
                swapUsedBytes: reading.swapUsedBytes,
                diskReadBytes: reading.diskReadBytes,
                diskWriteBytes: reading.diskWriteBytes,
                networkRxBytes: reading.networkRxBytes,
                networkTxBytes: reading.networkTxBytes,
                outOfMemory: reading.outOfMemory,
                vcpus: reading.vcpus,
                memoryBytes: reading.memoryBytes
            ))
        }
        telemetry.relink(jobs: history.recordedJobs)
        await ingestHooks?()
    }
}

private extension TelemetryRecorder {
    func loop() async {
        await telemetry.load()
        await history.load()
        while !Task.isCancelled {
            await sampleOnce()
            let nanoseconds = UInt64(max(interval, 0.01) * 1_000_000_000)
            try? await Task.sleep(nanoseconds: nanoseconds)
        }
    }
}
