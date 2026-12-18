@testable import HistoryDomain
import VirtualMachineDomain
import XCTest

final class AllocationAdvisorTests: XCTestCase {
    private let advisor = AllocationAdvisor()
    private let current = RunnerMix(macOS: 1, linux: 5)

    // MARK: Rejecting a poor fit

    func testShortSampleWithholdsAdviceButStillReplaysTheCurrentMix() async throws {
        let fixture = try SampleFixture.load()
        let client = FakeHistoryClient()
        client.runs[fixture.repository] = fixture.jobsByRun
        client.hiddenRuns[fixture.repository] = 2
        let now = date(fixture.importedAt)
        var ledger = JobHistoryLedger(host: "test-host", recordingSince: now)
        await JobHistoryImporter(client: client).importJobs(into: &ledger, runnerScope: .organization, routing: routing, now: now)

        let advice = advisor.advise(
            AllocationHistory(ledger: ledger, now: now),
            current: RunnerMix(macOS: 4, linux: 3),
            limits: SyntheticHistory.limits,
            fit: SyntheticHistory.capacity().fit
        )

        XCTAssertNil(advice.suggestion)
        XCTAssertTrue(advice.reasons.contains(.importIncomplete(.partial)))
        XCTAssertTrue(advice.reasons.contains { if case .shortCoverage = $0 { true } else { false } })
        XCTAssertTrue(advice.reasons.contains(.availabilityNotRecorded))
        XCTAssertTrue(advice.assumedAlwaysAvailable)
        let mac = try XCTUnwrap(advice.comparisons.first { $0.pool == .macOS })
        let linux = try XCTUnwrap(advice.comparisons.first { $0.pool == .linux })
        XCTAssertEqual([mac.window, linux.window], [.diagnostic, .diagnostic])
        XCTAssertEqual([mac.jobs, linux.jobs], [31, 43])
        XCTAssertEqual([mac.simulatedP90, linux.simulatedP90], [519, 316], "8m 39s and 5m 16s")
        XCTAssertEqual([mac.observedP90, linux.observedP90], [852, 1_303])
        XCTAssertEqual(linux.error, 987, "16m 27s")
        XCTAssertFalse(linux.isWithinLimit)
    }

    func testFullLengthHistoryWithTheSampleLinuxMissStillWithholds() throws {
        let ledger = SyntheticHistory.ledger(linuxExtraWait: 987)
        let advice = advise(ledger)

        XCTAssertNil(advice.suggestion)
        let misses = advice.reasons.compactMap { if case let .baselineMiss(comparison) = $0 { comparison } else { nil } }
        XCTAssertEqual(Set(misses.map(\.pool)), [.linux])
        XCTAssertTrue(misses.allSatisfy { ($0.error ?? 0) >= 987 })
        XCTAssertFalse(advice.reasons.contains { if case .shortCoverage = $0 { true } else { false } })
    }

    // MARK: A valid change

    func testCompleteHistorySuggestsAValidatedMixAndShowsWhoGetsSlower() throws {
        let ledger = SyntheticHistory.ledger()
        let advice = advise(ledger)

        XCTAssertEqual(advice.reasons, [])
        let suggestion = try XCTUnwrap(advice.suggestion)
        XCTAssertEqual(suggestion.proposed, RunnerMix(macOS: 2, linux: 4))
        XCTAssertEqual(suggestion.validationWindow, DateInterval(start: SyntheticHistory.end.addingTimeInterval(-7 * 86_400), end: SyntheticHistory.end))
        XCTAssertEqual(suggestion.trainingWindow, DateInterval(start: SyntheticHistory.start, end: SyntheticHistory.end.addingTimeInterval(-7 * 86_400)))
        XCTAssertLessThan(suggestion.totalWaitChange, 0)
        XCTAssertEqual(suggestion.weeklySavingShares.count, 4)
        XCTAssertGreaterThan(suggestion.savingRange.lowerBound, 0)
        let mac = try XCTUnwrap(suggestion.pools.first { $0.pool == .macOS })
        let linux = try XCTUnwrap(suggestion.pools.first { $0.pool == .linux })
        XCTAssertEqual([mac.currentCount, mac.proposedCount, linux.currentCount, linux.proposedCount], [1, 2, 5, 4])
        XCTAssertLessThan(try XCTUnwrap(mac.projectedP90), try XCTUnwrap(mac.currentP90))
        XCTAssertFalse(mac.isSlower)
        XCTAssertTrue(linux.isSlower, "the fifth Linux job of the morning burst now waits")
        XCTAssertLessThanOrEqual(try XCTUnwrap(mac.modelError), 120)

        // An independent brute force over every mix the host fits picks the same winner from the training weeks.
        let history = AllocationHistory(ledger: ledger, now: SyntheticHistory.end)
        let capacity = SyntheticHistory.capacity()
        let trainingEnd = SyntheticHistory.end.addingTimeInterval(-7 * 86_400)
        var totals: [RunnerMix: TimeInterval] = [:]
        for macOS in 1 ... 2 {
            for linux in 1 ... 8 where capacity.fit(RunnerMix(macOS: macOS, linux: linux)).fits {
                totals[RunnerMix(macOS: macOS, linux: linux)] = naiveTotalWait(ledger, mix: RunnerMix(macOS: macOS, linux: linux), before: trainingEnd)
            }
        }
        XCTAssertNil(totals[RunnerMix(macOS: 2, linux: 5)], "16 cores do not fit beside the 4-core reserve")
        let best = totals.filter { $0.key != current }.max { $0.value > $1.value || ($0.value == $1.value && $0.key.total > $1.key.total) }
        XCTAssertEqual(best?.key, RunnerMix(macOS: 2, linux: 4))
        XCTAssertEqual(history.coverage?.duration, 28 * 86_400)
    }

    func testIdenticalRowsInAnotherOrderGiveIdenticalAdvice() {
        let ledger = SyntheticHistory.ledger()
        var reordered = JobHistoryLedger(host: "example-host", recordingSince: ledger.recordingSince)
        for record in ledger.lifecycle {
            reordered.record(record)
        }
        for chunk in stride(from: 0, to: ledger.jobs.count, by: 37).reversed() {
            reordered.upsert(Array(ledger.jobs[chunk ..< min(chunk + 37, ledger.jobs.count)].reversed()))
        }
        let covered = DateInterval(start: SyntheticHistory.start, end: SyntheticHistory.end)
        reordered.apply(JobImport(date: SyntheticHistory.end, jobs: [], covered: ["example-org/app": covered], outcome: .complete))

        XCTAssertEqual(advise(ledger), advise(reordered))
        XCTAssertEqual(advise(ledger), advise(ledger))
    }

    func testNoSavingIsATieAndKeepsTheCurrentMix() {
        let ledger = SyntheticHistory.ledger { _ in [.init(hour: 9, macOS: 1, linux: 2), .init(hour: 15, macOS: 1, linux: 2)] }
        let advice = advise(ledger)
        XCTAssertNil(advice.suggestion)
        XCTAssertEqual(advice.reasons, [.tie])
    }

    func testGainsMissingFromOneTrainingWeekAreUnstable() {
        let ledger = SyntheticHistory.ledger { day in
            (14 ..< 21).contains(day) ? [.init(hour: 9, macOS: 1, linux: 4)] : SyntheticHistory.defaultBursts(day)
        }
        let advice = advise(ledger)
        XCTAssertNil(advice.suggestion)
        XCTAssertEqual(advice.reasons, [.unstable(RunnerMix(macOS: 2, linux: 4), week: 3, saved: 0)])
    }

    func testGainsThatVanishInTheValidationWeekAreWithheld() {
        let ledger = SyntheticHistory.ledger { day in
            day >= 21
                ? [.init(hour: 9, macOS: 1, linux: 4), .init(hour: 12, macOS: 1, linux: 4), .init(hour: 15, macOS: 1, linux: 4)]
                : SyntheticHistory.defaultBursts(day)
        }
        let advice = advise(ledger)
        XCTAssertNil(advice.suggestion)
        guard case let .validationShortfall(mix, saved, _)? = advice.reasons.first else {
            return XCTFail("\(advice.reasons)")
        }
        XCTAssertEqual(mix, RunnerMix(macOS: 2, linux: 4))
        XCTAssertLessThanOrEqual(saved, 0)
    }

    func testAMixThatSlowsAPoolBeyondItsLimitIsNotOffered() {
        let ledger = SyntheticHistory.ledger()
        // Only three Linux guests fit beside two macOS guests: the total wait falls, but Linux waits grow past their limit.
        let advice = advisor.advise(AllocationHistory(ledger: ledger, now: SyntheticHistory.end), current: current, limits: SyntheticHistory.limits) { mix in
            let fits = mix == RunnerMix(macOS: 2, linux: 3)
            let requirements = MixRequirements(cpuCores: 0, memoryBytes: 0, virtualMachineStorageBytes: 0, startupStorageBytes: 0)
            return MixFit(requirements: requirements, shortfalls: fits ? [] : ["Not enough CPU"], conditions: [])
        }
        XCTAssertNil(advice.suggestion)
        guard case let .poolLimit(mix, pool, slowdown, limit)? = advice.reasons.first else {
            return XCTFail("\(advice.reasons)")
        }
        XCTAssertEqual(mix, RunnerMix(macOS: 2, linux: 3))
        XCTAssertEqual(pool, .linux)
        XCTAssertGreaterThan(slowdown, limit)
    }

    func testUnknownHostCapacityWithholdsAndNoFittingMixSaysSo() {
        let ledger = SyntheticHistory.ledger()
        let unknown = advise(ledger, capacity: SyntheticHistory.capacity(guests: .unknown("tart list failed")))
        XCTAssertNil(unknown.suggestion)
        XCTAssertEqual(unknown.reasons, [.capacityUnknown(["Running guests are unknown: tart list failed"])])

        let external = ["/other/a", "/other/b"].map { RunningGuest(vmDirectory: $0, spec: SyntheticHistory.macTemplate) }
        let crowded = advise(ledger, capacity: SyntheticHistory.capacity(guests: .known(external)))
        XCTAssertNil(crowded.suggestion, "two external macOS guests leave no room for a second managed one")
        XCTAssertNotEqual(crowded.suggestion?.proposed.macOS, 2)
    }

    func testMissingAvailabilityAndPartialImportsWithhold() {
        let partial = ImportOutcome.partial([RepositoryProblem(repository: "example-org/other", kind: .incomplete)])
        let advice = advise(SyntheticHistory.ledger(recordAvailability: false, outcome: partial))
        XCTAssertNil(advice.suggestion)
        XCTAssertTrue(advice.reasons.contains(.availabilityNotRecorded))
        XCTAssertTrue(advice.reasons.contains(.importIncomplete(.partial)))
    }

    func testTooFewJobsWithholdsOnBothSidesOfTheMinimum() {
        var rules = AllocationRules()
        let ledger = SyntheticHistory.ledger()
        let history = AllocationHistory(ledger: ledger, now: SyntheticHistory.end)
        let validation = DateInterval(start: SyntheticHistory.end.addingTimeInterval(-7 * 86_400), end: SyntheticHistory.end)
        let validationMacJobs = history.measuredJobs(.macOS, in: validation)
        let fit = SyntheticHistory.capacity().fit
        rules.minimumValidationJobs = validationMacJobs
        XCTAssertNotNil(AllocationAdvisor(rules: rules).advise(history, current: current, limits: SyntheticHistory.limits, fit: fit).suggestion)
        rules.minimumValidationJobs = validationMacJobs + 1
        let advice = AllocationAdvisor(rules: rules).advise(history, current: current, limits: SyntheticHistory.limits, fit: fit)
        XCTAssertNil(advice.suggestion)
        XCTAssertTrue(advice.reasons.contains(.tooFewJobs(.macOS, .validation, validationMacJobs, needed: validationMacJobs + 1)))
    }

    // A pool with jobs in the training weeks and none in the validation week has no evidence there, not a pass.
    func testAPoolWithNoJobsInTheValidationWeekWithholdsInsteadOfBeingSkipped() {
        let quietWeek = { (day: Int) -> [SyntheticHistory.Burst] in
            day < 21 ? SyntheticHistory.defaultBursts(day) : [SyntheticHistory.Burst(hour: 9, macOS: 0, linux: 5)]
        }
        let advice = advise(SyntheticHistory.ledger(bursts: quietWeek))
        XCTAssertNil(advice.suggestion)
        XCTAssertTrue(advice.reasons.contains(.tooFewJobs(.macOS, .validation, 0, needed: AllocationRules().minimumValidationJobs)))
    }

    func testThresholdsOnBothSides() {
        let rules = AllocationRules()
        XCTAssertTrue(rules.coverageIsSufficient(28 * 86_400 - 3_600))
        XCTAssertFalse(rules.coverageIsSufficient(28 * 86_400 - 3_601))
        XCTAssertEqual(rules.baselineErrorLimit(observed: 100), 120)
        XCTAssertEqual(rules.baselineErrorLimit(observed: 1_303), 521)
        XCTAssertEqual(rules.slowdownLimit(current: 100), 60)
        XCTAssertEqual(rules.slowdownLimit(current: 1_000), 250)
        XCTAssertEqual(rules.minimumSaving(current: 1_000, weeks: 1), 900)
        XCTAssertEqual(rules.minimumSaving(current: 100_000, weeks: 1), 10_000)
        XCTAssertEqual(AllocationRules.nearestRank(0.9, of: Array(1 ... 10).map(TimeInterval.init)), 9)
        XCTAssertEqual(AllocationRules.nearestRank(0.9, of: Array(1 ... 11).map(TimeInterval.init)), 10)

        let comparison = { (observed: TimeInterval, simulated: TimeInterval) in
            let limit = rules.baselineErrorLimit(observed: observed)
            return PoolComparison(pool: .linux, window: .training, jobs: 50, observedP90: observed, simulatedP90: simulated, errorLimit: limit)
        }
        XCTAssertTrue(comparison(1_303, 782).isWithinLimit)
        XCTAssertFalse(comparison(1_303, 781).isWithinLimit)
    }

    func testMinimumSavingOnBothSides() {
        let ledger = SyntheticHistory.ledger()
        let history = AllocationHistory(ledger: ledger, now: SyntheticHistory.end)
        let proposed = RunnerMix(macOS: 2, linux: 4)
        var cache = ReplayCache(history: history, turnaround: 60)
        let validation = DateInterval(start: SyntheticHistory.end.addingTimeInterval(-7 * 86_400), end: SyntheticHistory.end)
        let training = DateInterval(start: SyntheticHistory.start, end: validation.start)
        let trainingPerWeek = ((cache.totalWait(current, in: training) - cache.totalWait(proposed, in: training)) / 3).rounded(.down)
        let validationSaved = cache.totalWait(current, in: validation) - cache.totalWait(proposed, in: validation)
        var rules = AllocationRules()
        rules.minimumSavingPerWeek = min(trainingPerWeek, validationSaved)
        let fit = SyntheticHistory.capacity().fit
        let suggestion = AllocationAdvisor(rules: rules).advise(history, current: current, limits: SyntheticHistory.limits, fit: fit).suggestion
        XCTAssertEqual(suggestion?.proposed, proposed)
        rules.minimumSavingPerWeek += 1
        let withheld = AllocationAdvisor(rules: rules).advise(history, current: current, limits: SyntheticHistory.limits, fit: fit)
        XCTAssertNil(withheld.suggestion)
        XCTAssertTrue(withheld.reasons.contains { if case .validationShortfall = $0 { true } else if case .smallSaving = $0 { true } else { false } })
    }

    // MARK: Replay mechanics

    func testJobRunningAcrossTheCoverageStartKeepsItsSlot() {
        let coverage = DateInterval(start: date("2031-05-01T00:00:00Z"), duration: 86_400)
        let running = JobRecord.finished(id: 1, created: "2031-04-30T23:00:00Z", started: "2031-04-30T23:30:00Z", completed: "2031-05-01T01:00:00Z")
        let arriving = JobRecord.finished(id: 2, created: "2031-05-01T00:10:00Z", started: "2031-05-01T00:10:00Z", completed: "2031-05-01T00:20:00Z")
        let jobs = [running, arriving].compactMap { ReplayJob($0, coverage: coverage) }.sorted(by: ReplayJob.order)

        let replay = PoolReplay(jobs: jobs, slots: 1, turnaround: 60, unavailable: [])

        XCTAssertEqual(replay.outcomes.count, 1, "the job already running has no wait of its own")
        XCTAssertEqual(replay.outcomes.first?.simulatedWait, 50 * 60 + 60)
    }

    func testNothingStartsWhileThePoolIsUnavailableButRunningJobsFinish() {
        let base = date("2031-05-01T00:00:00Z")
        let jobs = [
            ReplayJob(repository: "r", jobID: 1, arrival: base, duration: 3_600, observedWait: 0),
            ReplayJob(repository: "r", jobID: 2, arrival: base.addingTimeInterval(1_800), duration: 600, observedWait: 0)
        ]
        let outage = DateInterval(start: base.addingTimeInterval(600), duration: 7_200)

        let replay = PoolReplay(jobs: jobs, slots: 2, turnaround: 60, unavailable: [outage])

        let expectedWaits: [TimeInterval] = [0, 7_800 - 1_800]
        XCTAssertEqual(replay.outcomes.map(\.simulatedWait), expectedWaits)
    }

    func testUnavailabilityComesFromLifecycleIncludingUnseenStops() {
        let base = date("2031-05-01T00:00:00Z")
        let span = DateInterval(start: base, duration: 10 * 3_600)
        let event = { (kind: VirtualMachineLifecycleEvent.Kind, hours: Double) in
            LifecycleRecord(
                date: base.addingTimeInterval(hours * 3_600),
                pool: .linux,
                event: VirtualMachineLifecycleEvent(kind: kind, slot: nil, template: "t")
            )
        }
        let records = [event(.fleetStarted, -1), event(.fleetStopped, 2), event(.fleetStarted, 3), event(.started, 4), event(.fleetStarted, 6)]

        XCTAssertEqual(AllocationHistory.unavailable(records, within: span), [
            DateInterval(start: base.addingTimeInterval(2 * 3_600), duration: 3_600),
            DateInterval(start: base.addingTimeInterval(4 * 3_600), duration: 2 * 3_600)
        ])
    }

    func testFiftyThousandJobsReplayQuickly() {
        let ledger = SyntheticHistory.ledger { _ in (0 ..< 24).map { .init(hour: Double($0), macOS: 2, linux: 72) } }
        XCTAssertGreaterThan(ledger.jobs.count, 49_000)
        let started = Date()
        _ = advise(ledger)
        XCTAssertLessThan(Date().timeIntervalSince(started), 20)
    }
}

// MARK: Helpers

private extension AllocationAdvisorTests {
    func advise(_ ledger: JobHistoryLedger, capacity: AllocationCapacity = SyntheticHistory.capacity()) -> AllocationAdvice {
        advisor.advise(AllocationHistory(ledger: ledger, now: SyntheticHistory.end), current: current, limits: SyntheticHistory.limits, fit: capacity.fit)
    }

    /// A deliberately plain replay, written apart from `PoolReplay`, used only to cross-check the winner.
    func naiveTotalWait(_ ledger: JobHistoryLedger, mix: RunnerMix, before end: Date) -> TimeInterval {
        var total: TimeInterval = 0
        for pool in RunnerPool.allCases {
            let jobs = ledger.jobs.filter { $0.pool == pool }.sorted { ($0.createdAt, $0.jobID) < ($1.createdAt, $1.jobID) }
            var free = Array(repeating: Date.distantPast, count: mix[pool])
            for job in jobs {
                let slot = free.indices.min { (free[$0], $0) < (free[$1], $1) }!
                let start = max(job.createdAt, free[slot])
                free[slot] = start + job.completedAt!.timeIntervalSince(job.startedAt!) + 60
                if job.createdAt < end {
                    total += start.timeIntervalSince(job.createdAt)
                }
            }
        }
        return total
    }
}

private extension JobRecord {
    static func finished(id: Int, created: String, started: String, completed: String) -> JobRecord {
        JobRecord(
            repository: "example-org/app", jobID: id, runID: id, runAttempt: 1, workflow: "CI", pool: .linux, ranHere: true, status: .completed,
            conclusion: "success", createdAt: date(created), startedAt: date(started), completedAt: date(completed), runnerName: "linux-template-1"
        )
    }
}
