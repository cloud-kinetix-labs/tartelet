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
    /// The fleet name `--host` resolves to: the name its Mac's data is counted under.
    let filter: String?
    let refusal: DiagnosisOutcome?

    init(_ input: DiagnosisInput) {
        let stored = input.ledger.hosts.values.sorted { $0.name < $1.name }
        let statuses = stored.map { ($0, FleetAnalytics.status(of: $0, now: input.now, staleAfter: FleetRetention.staleAfter)) }
        let fresh = statuses.filter { $0.1 == "ok" }.map(\.0)
        let counted = Self.countedNames(fresh)
        let filter = input.host.map { counted[$0] ?? $0 }
        self.filter = filter
        hosts = statuses.map { host, status in
            DiagnosisHost(name: host.name, status: status, used: status == "ok" && (filter == nil || counted[host.name] == filter))
        }
        var seen = Set<JobMatch>()
        var collected: [FleetJob] = []
        var hours: [String: [SnapshotHostHour]] = [:]
        var pools: [String: [SnapshotPool]] = [:]
        let firstHour = FleetCalendar.hourStart(input.since)
        for host in fresh where counted[host.name] == host.name {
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
        jobs = filter.map { name in sorted.filter { $0.host == name } } ?? sorted
        self.hours = hours
        self.pools = pools
        refusal = Self.refusal(input, statuses: statuses)
    }

    /// Two fleet names can reach the same Mac (one `hostID`). Its jobs, hours and pools count once, under `local` when
    /// that is one of its names, otherwise under its first name; `--host` with any of its names diagnoses it.
    static func countedNames(_ fresh: [StoredHostSnapshot]) -> [String: String] {
        let ordered = fresh.sorted { ($0.name == FleetLedger.thisMac ? 0 : 1, $0.name) < ($1.name == FleetLedger.thisMac ? 0 : 1, $1.name) }
        var owners: [String: String] = [:]
        var names: [String: String] = [:]
        for host in ordered {
            let mac = host.snapshot?.hostID ?? "name \(host.name)"
            let owner = owners[mac] ?? host.name
            owners[mac] = owner
            names[host.name] = owner
        }
        return names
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

    /// Mean hourly utilization, only when readings span enough days to call the host idle.
    func meanUtilization(_ host: String) -> Double? {
        let readings = (hours[host] ?? []).filter { $0.utilization != nil }
        guard Set(readings.map { FleetCalendar.utc.startOfDay(for: $0.hourStart) }).count >= DiagnosisRules.minimumDays else {
            return nil
        }
        let values = readings.compactMap(\.utilization)
        return values.reduce(0, +) / Double(values.count)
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
                    + "and memory, where \(DiagnosisRules.minimumGroupJobs) or more jobs read it, between 50% and 90% of RAM. "
                    + "Host memory pressure alone never grows a VM."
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
        // Memory advice needs as many VM readings as CPU advice needs jobs.
        let memoryPeak = memoryShares.count >= rules.minimumGroupJobs ? rules.p90(memoryShares) : nil
        let pressureJobs = rows.filter { ($0.memoryPressureSamples ?? 0) > 0 }.count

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
        // Host memory pressure is the Mac's, not the VM's: a bigger VM would make it worse, so it is evidence, never a reason to grow.
        if let memoryPeak, memoryPeak >= rules.memoryBusy {
            memory = rules.roundUpGiB(Double(key.memoryBytes) * 1.5)
            confidences.append(rules.confidence(
                samples: memoryShares.count, minimum: rules.minimumGroupJobs, strength: (memoryPeak - rules.memoryBusy) / 0.1
            ))
            var memoryText = "the VM process reaches \(Int((memoryPeak * 100).rounded()))% of \(rules.gib(key.memoryBytes))"
            if pressureJobs > 0 {
                memoryText += ", and the host was under memory pressure during \(pressureJobs) of \(rows.count) jobs"
            }
            reasons.append(memoryText)
        } else if let memoryPeak, memoryPeak <= rules.memoryIdle, key.memoryBytes >= rules.shrinkMemoryFrom,
                  let largest = rows.compactMap(\.peakMemoryBytes).max() {
            let proposed = max(rules.minimumMemory, rules.roundUpGiB(Double(largest) * rules.memoryHeadroom))
            if proposed < key.memoryBytes {
                memory = proposed
                confidences.append(rules.confidence(
                    samples: memoryShares.count, minimum: rules.minimumGroupJobs, strength: (rules.memoryIdle - memoryPeak) / rules.memoryIdle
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
        var utilization: DiagnosisEstimate?
        if vcpus != key.vcpus {
            utilization = DiagnosisEstimate(
                metric: "vmCPUPeakPercent", current: rules.round(cpuPeak * 100, places: 1),
                estimated: rules.round(cpuPeak * Double(key.vcpus) / Double(vcpus) * 100, places: 1)
            )
        } else if let memoryPeak {
            utilization = DiagnosisEstimate(
                metric: "vmMemoryPeakPercent", current: rules.round(memoryPeak * 100, places: 1),
                estimated: rules.round(memoryPeak * Double(key.memoryBytes) / Double(memory) * 100, places: 1)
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
        if let filter, pools[filter] == nil {
            return .withheld(.noPoolCounts, "\(filter)'s snapshot carries no pool sizes. Snapshots from older versions leave them out.")
        }
        guard !pools.isEmpty else {
            return .withheld(.noPoolCounts, "No fresh snapshot carries its pool sizes. Snapshots from older versions leave them out.")
        }
        var found: [DiagnosisRecommendation] = []
        var notes: [String] = []
        var thin = 0
        for pool in RunnerPool.allCases.map(\.rawValue) {
            // Only Macs that report their pool sizes, so the queue and the VM count describe the same capacity.
            let rows = fleetJobs.filter { pools[$0.host] != nil && $0.job.pool == pool && $0.job.queueWaitSeconds != nil }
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
                found.append(recommendation)
            } else {
                notes.append("\(pool) queues, but no fresh host with its template is below its VM limit and quiet enough to take one more")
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
        let running = pools.keys.sorted().filter { !(count(of: pool, on: $0)?.template ?? "").isEmpty }
        let candidates = running.filter { count(of: pool, on: $0)?.canGrow == true && (filter == nil || $0 == filter) }
        let total = max(1, running.compactMap { count(of: pool, on: $0)?.count }.reduce(0, +))
        let created = rows.map(\.job.createdAt)
        let ended = rows.compactMap(\.job.completedAt)
        let span = max(3_600, (ended.max() ?? .distantPast).timeIntervalSince(created.min() ?? .distantPast))
        let busy = rows.compactMap(\.job.durationSeconds).map { max(0, $0) }.reduce(0, +) / (Double(total) * span)
        let scale = Double(total) / Double(total + 1)
        let waits = rows.compactMap(\.job.queueWaitSeconds).map { max(0, $0) }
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
            guard waits.count >= rules.minimumGroupJobs, let p90 = rules.p90(waits), p90 >= rules.queueBusySeconds else {
                return nil
            }
            return (host, p90)
        }.sorted { ($1.1, $0.0) < ($0.1, $1.0) }
        for (host, hostP90) in ranked {
            for other in RunnerPool.allCases.map(\.rawValue) where other != pool {
                guard let spare = count(of: other, on: host), spare.count >= 1, let current = count(of: pool, on: host)?.count else {
                    continue
                }
                let otherWaits = jobs(on: host, pool: other)
                guard otherWaits.count >= rules.minimumGroupJobs, let otherP90 = rules.p90(otherWaits),
                      otherP90 <= rules.queueQuietSeconds else {
                    continue
                }
                var next = base
                next.target.host = host
                next.evidence.append(DiagnosisEvidence(metric: "hostQueueWaitP90Seconds", value: rules.round(hostP90, places: 1)))
                next.evidence.append(DiagnosisEvidence(metric: "otherPoolQueueWaitP90Seconds", value: rules.round(otherP90, places: 1)))
                next.summary = "\(pool) jobs on \(host) wait \(Int(hostP90.rounded())) s at p90 while its \(other) pool waits "
                    + "\(Int(otherP90.rounded())) s with \(spare.count) VM\(spare.count == 1 ? "" : "s") and \(pool) at \(current). "
                    + "Let the allocation review there rebalance the two pools; it picks the counts, so preview it with --dry-run."
                next.changes = []
                // The review picks the counts, so a model of one more VM would estimate a change nobody asked for.
                next.queueWait = nil
                next.utilization = nil
                next.savedSeconds = nil
                next.confidence = rules.confidence(
                    samples: min(jobs(on: host, pool: pool).count, otherWaits.count), minimum: rules.minimumGroupJobs,
                    strength: (hostP90 - rules.queueBusySeconds) / 480
                )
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
