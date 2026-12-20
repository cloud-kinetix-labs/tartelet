import Foundation
import VirtualMachineDomain

struct FleetJob {
    var host: String
    var job: SnapshotJob
}

private struct SpecGroup: Hashable, Comparable {
    var host: String
    var pool: String
    var vcpus: Int
    var memoryBytes: UInt64

    static func < (lhs: Self, rhs: Self) -> Bool {
        (lhs.host, lhs.pool, lhs.vcpus, lhs.memoryBytes) < (rhs.host, rhs.pool, rhs.vcpus, rhs.memoryBytes)
    }
}

/// What the fleet store says inside the window, from hosts whose snapshot is fresh.
struct FleetEvidence {
    let hosts: [DiagnosisHost]
    /// Jobs of every fresh host, for comparisons across hosts.
    let fleetJobs: [FleetJob]
    /// Jobs of the diagnosed hosts: every fresh host, or the one `--host` names.
    let jobs: [FleetJob]
    let hours: [String: [SnapshotHostHour]]
    let pools: [String: [SnapshotPool]]
    let filter: String?
    let refusal: DiagnosisOutcome?

    init(_ input: DiagnosisInput) {
        let stored = input.ledger.hosts.values.sorted { $0.name < $1.name }
        let statuses = stored.map { ($0, FleetAnalytics.status(of: $0, now: input.now, staleAfter: FleetRetention.staleAfter)) }
        let fresh = statuses.filter { $0.1 == "ok" }.map(\.0)
        filter = input.host
        hosts = statuses.map { host, status in
            DiagnosisHost(name: host.name, status: status, used: status == "ok" && (input.host == nil || input.host == host.name))
        }
        var seen = Set<JobMatch>()
        var collected: [FleetJob] = []
        var hours: [String: [SnapshotHostHour]] = [:]
        var pools: [String: [SnapshotPool]] = [:]
        let firstHour = FleetCalendar.hourStart(input.since)
        for host in fresh {
            for job in host.snapshot?.jobs ?? [] where job.createdAt >= input.since && seen.insert(job.identity).inserted {
                collected.append(FleetJob(host: host.name, job: job))
            }
            hours[host.name] = (host.snapshot?.hostHours ?? []).filter { $0.hourStart >= firstHour }
            if let sizes = host.snapshot?.pools {
                pools[host.name] = sizes
            }
        }
        let sorted = collected.sorted { left, right in
            (left.job.createdAt, left.job.repository, left.job.jobID) < (right.job.createdAt, right.job.repository, right.job.jobID)
        }
        fleetJobs = sorted
        jobs = input.host.map { name in sorted.filter { $0.host == name } } ?? sorted
        self.hours = hours
        self.pools = pools
        refusal = Self.refusal(input, statuses: statuses)
    }

    private static func refusal(_ input: DiagnosisInput, statuses: [(StoredHostSnapshot, String)]) -> DiagnosisOutcome? {
        if statuses.isEmpty {
            if let problem = input.storageProblem {
                return .withheld(.fleetStoreUnreadable, problem)
            }
            return .withheld(.noFleetData, "The fleet store is empty. `tartelet analytics fleet` fills it.")
        }
        if let name = input.host, !statuses.contains(where: { $0.0.name == name }) {
            return .withheld(.noFleetData, "\(name) has no snapshot in the fleet store. `tartelet analytics fleet` imports one.")
        }
        if let name = input.host, let status = statuses.first(where: { $0.0.name == name })?.1, status != "ok" {
            return .withheld(.staleFleetData, "\(name) is \(status). `tartelet analytics fleet` refreshes it.")
        }
        if !statuses.contains(where: { $0.1 == "ok" }) {
            let listed = statuses.map { "\($0.0.name) \($0.1)" }.joined(separator: ", ")
            return .withheld(.staleFleetData, "No host has a fresh snapshot (\(listed)). `tartelet analytics fleet` refreshes them.")
        }
        return nil
    }

    var hostHours: [SnapshotHostHour] {
        hours.filter { filter == nil || $0.key == filter }.sorted { $0.key < $1.key }.flatMap(\.value)
    }

    func count(of pool: String, on host: String) -> SnapshotPool? {
        pools[host]?.first { $0.pool == pool }
    }

    func meanUtilization(_ host: String) -> Double? {
        let values = (hours[host] ?? []).compactMap(\.utilization)
        return values.isEmpty ? nil : values.reduce(0, +) / Double(values.count)
    }
}

// MARK: - VM right-sizing

extension FleetEvidence {
    func rightSizing() -> DiagnosisOutcome {
        guard !jobs.isEmpty else {
            return .withheld(.tooFewJobs, "No job ran in the window on the diagnosed hosts.")
        }
        var groups: [SpecGroup: [SnapshotJob]] = [:]
        for row in jobs {
            guard let pool = row.job.pool, let vcpus = row.job.vcpus, vcpus > 0, let memory = row.job.memoryBytes, memory > 0,
                  !row.job.cpuPercents.isEmpty else {
                continue
            }
            groups[SpecGroup(host: row.host, pool: pool, vcpus: vcpus, memoryBytes: memory), default: []].append(row.job)
        }
        guard !groups.isEmpty else {
            return .withheld(
                .noVMSpec,
                "None of the \(jobs.count) jobs in the window has CPU samples with its VM's vCPU count and RAM. Snapshots from older versions leave them out."
            )
        }
        let eligible = groups.filter { $0.value.count >= DiagnosisRules.minimumGroupJobs }
        guard !eligible.isEmpty else {
            let largest = groups.values.map(\.count).max() ?? 0
            return .withheld(
                .tooFewJobs,
                "The largest group of jobs on one host, pool and VM size has \(largest); right-sizing needs \(DiagnosisRules.minimumGroupJobs)."
            )
        }
        let found = eligible.keys.sorted().compactMap { key in rightSize(key, rows: eligible[key] ?? []) }
        if found.isEmpty {
            return .noFinding(
                "\(eligible.count) VM size\(eligible.count == 1 ? "" : "s") checked: CPU peaks stay between 40% and 90% of the vCPUs, "
                    + "and memory between 50% and 90% of RAM without host memory pressure."
            )
        }
        return .found(found)
    }

    private func rightSize(_ key: SpecGroup, rows: [SnapshotJob]) -> DiagnosisRecommendation? {
        let rules = DiagnosisRules.self
        let capacity = Double(key.vcpus * 100)
        let peaks = rows.compactMap { TelemetryAnalytics.percentiles($0.cpuPercents).p95.map { $0 / capacity } }
        guard let cpuPeak = rules.p90(peaks) else {
            return nil
        }
        let memoryShares = rows.compactMap { $0.peakMemoryBytes.map { Double($0) / Double(key.memoryBytes) } }
        let memoryPeak = rules.p90(memoryShares)
        let pressureJobs = rows.filter { ($0.memoryPressureSamples ?? 0) > 0 }.count
        let pressureShare = Double(pressureJobs) / Double(rows.count)

        var vcpus = key.vcpus
        var memory = key.memoryBytes
        var confidences: [Double] = []
        var reasons: [String] = []
        let cpuText = "jobs peak at \(Int((cpuPeak * 100).rounded()))% of \(key.vcpus) vCPUs"
        if cpuPeak >= rules.cpuBusy {
            vcpus = key.vcpus + max(1, key.vcpus / 2)
            confidences.append(rules.confidence(samples: rows.count, minimum: rules.minimumGroupJobs, strength: (cpuPeak - rules.cpuBusy) / 0.1))
            reasons.append(cpuText)
        } else if cpuPeak <= rules.cpuIdle, key.vcpus > rules.minimumVCPUs {
            let proposed = max(rules.minimumVCPUs, Int((Double(key.vcpus) * cpuPeak / rules.cpuTarget).rounded(.up)))
            if proposed < key.vcpus {
                vcpus = proposed
                confidences.append(rules.confidence(
                    samples: rows.count, minimum: rules.minimumGroupJobs, strength: (rules.cpuIdle - cpuPeak) / rules.cpuIdle
                ))
                reasons.append(cpuText)
            }
        }
        if (memoryPeak ?? 0) >= rules.memoryBusy || pressureShare >= rules.memoryPressureShare {
            memory = rules.roundUpGiB(Double(key.memoryBytes) * 1.5)
            let strength = max(((memoryPeak ?? 0) - rules.memoryBusy) / 0.1, pressureShare)
            confidences.append(rules.confidence(
                samples: rows.count, minimum: rules.minimumGroupJobs, strength: strength, cap: rules.memoryPressureCap
            ))
            reasons.append(
                "the VM process reaches \(Int(((memoryPeak ?? 0) * 100).rounded()))% of \(rules.gib(key.memoryBytes)) "
                    + "and the host was under memory pressure during \(pressureJobs) of \(rows.count) jobs"
            )
        } else if let memoryPeak, memoryPeak <= rules.memoryIdle, key.memoryBytes >= rules.shrinkMemoryFrom,
                  let largest = rows.compactMap(\.peakMemoryBytes).max() {
            let proposed = max(rules.minimumMemory, rules.roundUpGiB(Double(largest) * rules.memoryHeadroom))
            if proposed < key.memoryBytes {
                memory = proposed
                confidences.append(rules.confidence(
                    samples: rows.count, minimum: rules.minimumGroupJobs, strength: (rules.memoryIdle - memoryPeak) / rules.memoryIdle
                ))
                reasons.append("the VM process uses at most \(rules.gib(largest)) of \(rules.gib(key.memoryBytes))")
            }
        }
        guard let confidence = confidences.min() else {
            return nil
        }
        var changes: [DiagnosisChange] = []
        if vcpus != key.vcpus {
            changes.append(DiagnosisChange(name: "vcpus", from: .number(Double(key.vcpus)), to: .number(Double(vcpus))))
        }
        if memory != key.memoryBytes {
            changes.append(DiagnosisChange(name: "memoryBytes", from: .number(Double(key.memoryBytes)), to: .number(Double(memory))))
        }
        var evidence = [
            DiagnosisEvidence(metric: "jobs", value: Double(rows.count)),
            DiagnosisEvidence(metric: "vcpus", value: Double(key.vcpus)),
            DiagnosisEvidence(metric: "memoryBytes", value: Double(key.memoryBytes)),
            DiagnosisEvidence(metric: "cpuPeakPercentP90", value: rules.round(cpuPeak * 100, places: 1)),
            DiagnosisEvidence(metric: "memoryPressureJobs", value: Double(pressureJobs))
        ]
        if let memoryPeak {
            evidence.append(DiagnosisEvidence(metric: "memoryPeakPercentP90", value: rules.round(memoryPeak * 100, places: 1)))
        }
        let utilization: DiagnosisEstimate
        if vcpus != key.vcpus {
            utilization = DiagnosisEstimate(
                metric: "vmCPUPeakPercent", current: rules.round(cpuPeak * 100, places: 1),
                estimated: rules.round(cpuPeak * Double(key.vcpus) / Double(vcpus) * 100, places: 1)
            )
        } else {
            let share = memoryPeak ?? 0
            utilization = DiagnosisEstimate(
                metric: "vmMemoryPeakPercent", current: rules.round(share * 100, places: 1),
                estimated: rules.round(share * Double(key.memoryBytes) / Double(memory) * 100, places: 1)
            )
        }
        let settingsKey = "\(key.pool).template"
        return DiagnosisRecommendation(
            kind: .vmRightSize,
            target: DiagnosisTarget(host: key.host, pool: key.pool),
            summary: "Give \(key.pool) runner VMs on \(key.host) \(vcpus) vCPUs and \(rules.gib(memory)): "
                + reasons.joined(separator: ", and ") + ". VM size comes from the template, so point \(settingsKey) at one that size.",
            evidence: evidence,
            confidence: confidence,
            queueWait: nil,
            utilization: utilization,
            savedSeconds: nil,
            changes: changes,
            apply: DiagnosisApply(
                route: .settingsSet, host: key.host, keys: [settingsKey],
                command: "tartelet settings set \(settingsKey) TEMPLATE"
            )
        )
    }
}

// MARK: - Pool mix across hosts

extension FleetEvidence {
    func poolRebalance() -> DiagnosisOutcome {
        guard !pools.isEmpty else {
            return .withheld(.noPoolCounts, "No fresh snapshot carries its pool sizes. Snapshots from older versions leave them out.")
        }
        var found: [DiagnosisRecommendation] = []
        var notes: [String] = []
        var thin = 0
        for pool in RunnerPool.allCases.map(\.rawValue) {
            let rows = fleetJobs.filter { $0.job.pool == pool && $0.job.queueWaitSeconds != nil }
            guard rows.count >= DiagnosisRules.minimumPoolJobs else {
                thin += 1
                notes.append("\(pool) has \(rows.count) jobs with a queue wait; needs \(DiagnosisRules.minimumPoolJobs)")
                continue
            }
            let waits = rows.compactMap(\.job.queueWaitSeconds)
            let fleetP90 = DiagnosisRules.p90(waits) ?? 0
            guard fleetP90 >= DiagnosisRules.queueBusySeconds else {
                notes.append("\(pool) jobs wait \(Int(fleetP90.rounded())) s at p90")
                continue
            }
            if let recommendation = rebalance(pool, rows: rows, fleetP90: fleetP90) {
                if filter == nil || recommendation.apply.host == filter {
                    found.append(recommendation)
                }
            } else {
                notes.append("\(pool) queues, but no fresh host with its template has spare room")
            }
        }
        if !found.isEmpty {
            return .found(found)
        }
        if thin == RunnerPool.allCases.count {
            return .withheld(.tooFewJobs, notes.joined(separator: "; ") + ".")
        }
        return .noFinding(notes.isEmpty ? "No pool change applies to \(filter ?? "the fleet")." : notes.joined(separator: "; ") + ".")
    }

    private func rebalance(_ pool: String, rows: [FleetJob], fleetP90: Double) -> DiagnosisRecommendation? {
        let rules = DiagnosisRules.self
        let candidates = pools.keys.sorted().filter { host in
            guard let entry = count(of: pool, on: host) else {
                return false
            }
            return !(entry.template ?? "").isEmpty
        }
        let total = max(1, candidates.compactMap { count(of: pool, on: $0)?.count }.reduce(0, +))
        let created = rows.map(\.job.createdAt)
        let ended = rows.compactMap(\.job.completedAt)
        let span = max(3_600, (ended.max() ?? .distantPast).timeIntervalSince(created.min() ?? .distantPast))
        let busy = rows.compactMap(\.job.durationSeconds).reduce(0, +) / (Double(total) * span)
        let scale = Double(total) / Double(total + 1)
        let waits = rows.compactMap(\.job.queueWaitSeconds)
        let base = DiagnosisRecommendation(
            kind: .poolRebalance,
            target: DiagnosisTarget(pool: pool),
            summary: "",
            evidence: [
                DiagnosisEvidence(metric: "jobs", value: Double(rows.count)),
                DiagnosisEvidence(metric: "queueWaitP90Seconds", value: rules.round(fleetP90, places: 1)),
                DiagnosisEvidence(metric: "poolVMs", value: Double(total)),
                DiagnosisEvidence(metric: "poolBusyPercent", value: rules.round(busy * 100, places: 1))
            ],
            confidence: rules.confidence(
                samples: rows.count, minimum: rules.minimumPoolJobs, strength: (fleetP90 - rules.queueBusySeconds) / 480
            ),
            queueWait: DiagnosisEstimate(
                metric: "queueWaitP90Seconds", current: rules.round(fleetP90, places: 1), estimated: rules.round(fleetP90 * scale, places: 1)
            ),
            utilization: DiagnosisEstimate(
                metric: "poolBusyPercent", current: rules.round(busy * 100, places: 1), estimated: rules.round(busy * 100 * scale, places: 1)
            ),
            savedSeconds: rules.round(waits.reduce(0, +) * (1 - scale), places: 1),
            changes: [],
            apply: DiagnosisApply(route: .settingsSet, host: nil, keys: [], command: nil)
        )
        if let mixed = sameHostMix(pool, base: base, candidates: candidates) {
            return mixed
        }
        let idle = candidates.compactMap { host in meanUtilization(host).map { (host, $0) } }
            .filter { $0.1 <= rules.idleHostUtilization }
            .min { ($0.1, $0.0) < ($1.1, $1.0) }
        guard let (host, utilization) = idle, let current = count(of: pool, on: host)?.count else {
            return nil
        }
        var next = base
        next.target.host = host
        next.evidence.append(DiagnosisEvidence(metric: "hostUtilizationPercent", value: rules.round(utilization, places: 1)))
        next.summary = "\(pool) jobs wait \(Int(fleetP90.rounded())) s at p90 across the fleet while \(host) averages "
            + "\(Int(utilization.rounded()))% busy. Run one more \(pool) runner VM there."
        next.changes = [DiagnosisChange(name: "\(pool).count", from: .number(Double(current)), to: .number(Double(current + 1)))]
        next.apply = DiagnosisApply(
            route: .settingsSet, host: host, keys: ["\(pool).count"], command: "tartelet settings set \(pool).count \(current + 1)"
        )
        return next
    }

    /// A host whose own other pool sits quiet can trade a VM between its pools, which `allocation apply` reviews.
    private func sameHostMix(_ pool: String, base: DiagnosisRecommendation, candidates: [String]) -> DiagnosisRecommendation? {
        let rules = DiagnosisRules.self
        let ranked = candidates.compactMap { host -> (String, Double)? in
            let waits = jobs(on: host, pool: pool)
            guard let p90 = rules.p90(waits), p90 >= rules.queueBusySeconds else {
                return nil
            }
            return (host, p90)
        }.sorted { ($1.1, $0.0) < ($0.1, $1.0) }
        for (host, hostP90) in ranked {
            for other in RunnerPool.allCases.map(\.rawValue) where other != pool {
                guard let spare = count(of: other, on: host), spare.count >= 1, let current = count(of: pool, on: host)?.count else {
                    continue
                }
                let otherP90 = rules.p90(jobs(on: host, pool: other)) ?? 0
                guard otherP90 <= rules.queueQuietSeconds else {
                    continue
                }
                var next = base
                next.target.host = host
                next.evidence.append(DiagnosisEvidence(metric: "hostQueueWaitP90Seconds", value: rules.round(hostP90, places: 1)))
                next.evidence.append(DiagnosisEvidence(metric: "otherPoolQueueWaitP90Seconds", value: rules.round(otherP90, places: 1)))
                next.summary = "\(pool) jobs on \(host) wait \(Int(hostP90.rounded())) s at p90 while its \(other) pool waits "
                    + "\(Int(otherP90.rounded())) s. Let the allocation review there move a VM from \(other) to \(pool); preview it with --dry-run."
                next.changes = [
                    DiagnosisChange(name: "\(pool).count", from: .number(Double(current)), to: .number(Double(current + 1))),
                    DiagnosisChange(name: "\(other).count", from: .number(Double(spare.count)), to: .number(Double(spare.count - 1)))
                ]
                next.apply = DiagnosisApply(
                    route: .allocationApply, host: host, keys: ["\(pool).count", "\(other).count"], command: "tartelet allocation apply"
                )
                return next
            }
        }
        return nil
    }

    private func jobs(on host: String, pool: String) -> [Double] {
        fleetJobs.filter { $0.host == host && $0.job.pool == pool }.compactMap(\.job.queueWaitSeconds)
    }
}
