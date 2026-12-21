@testable import ControlDomain
import ControlProtocol
import Foundation
import HistoryDomain
import VirtualMachineDomain
import XCTest

/// What `layout size` reads from the objects the app holds: the host reading, the guests, the pools and the history.
final class SizingInputTests: XCTestCase {
    private let gib: UInt64 = 1 << 30

    private func reading(
        pressure: MemoryPressure = .warning, swap: UInt64 = 37, guests: GuestInventory, committed: [ManagedGuest] = []
    ) -> HostCapacityReading {
        let roomy = StorageLocation(volume: "disk3s1", container: "disk3", containerFreeBytes: 2_000 * gib, volumeAvailableBytes: 2_000 * gib)
        let snapshot = HostSnapshot(
            physicalCPUCount: 16, physicalMemoryBytes: 128 * gib, memoryPressure: pressure, guests: guests,
            storage: [.virtualMachines: roomy, .cache: roomy, .startup: roomy], managedVirtualMachinesDirectory: "/vms",
            swapUsedBytes: swap * gib
        )
        return HostCapacityReading(
            policy: CapacityPolicy(), snapshot: snapshot,
            templates: [.macOS: GuestSpec(os: .macOS, cpuCount: 4, memoryBytes: 8 * gib)], committed: committed
        )
    }

    private func running(_ directory: String, _ os: GuestOS, _ cpus: Int, _ gibibytes: UInt64, name: String? = nil) -> RunningGuest {
        RunningGuest(vmDirectory: directory, spec: GuestSpec(os: os, cpuCount: cpus, memoryBytes: gibibytes * gib), displayName: name)
    }

    private var overCommittedGuests: [RunningGuest] {
        [
            running("/vms/dev-mac-01", .macOS, 6, 32),
            running("/vms/mac-template-1", .macOS, 4, 16),
            running("/other-library/dev-lnx-01", .linux, 4, 14),
            running("tools-vm", .other, 4, 12, name: "tools-vm")
        ]
    }

    private func input(_ reading: HostCapacityReading, history: AnalyticsSnapshot? = nil) -> VMSizing.Input {
        SizingInput.make(
            reading: reading, machines: [VMLayout.Machine(name: "dev-mac-01", guest: .darwin, use: .manualVM, isRunning: true)],
            pools: SizingInput.Pools(counts: [.macOS: 2, .linux: 0], maximums: [.macOS: 2, .linux: 6], templates: [.macOS: "mac-template"]),
            history: history.flatMap { SizingHistory.make($0, now: DiagnoseSeed.midnight) }, options: VMSizing.Options()
        )
    }

    func testTheHostReadingBecomesTheHostAndEachRunningGuestIsClassified() throws {
        let committed = [ManagedGuest(name: "mac-template-1", spec: GuestSpec(os: .macOS, cpuCount: 4, memoryBytes: 16 * gib))]
        let sizing = input(reading(guests: .known(overCommittedGuests), committed: committed))
        XCTAssertEqual(sizing.host.cpus, 16)
        XCTAssertEqual(sizing.host.memoryBytes, 128 * gib)
        XCTAssertEqual(sizing.host.pressure, .warning)
        XCTAssertEqual(sizing.host.swapUsedBytes, 37 * gib)
        XCTAssertEqual(sizing.host.cpuReserve, 4)
        XCTAssertEqual(sizing.host.macOSGuestLimit, 2)
        let byName = Dictionary(uniqueKeysWithValues: sizing.guests.map { ($0.name, $0) })
        XCTAssertEqual(byName["mac-template-1"]?.managed, true, "a runner clone a pool owns")
        XCTAssertEqual(byName["dev-mac-01"]?.managed, false)
        XCTAssertEqual(byName["dev-mac-01"]?.foreign, false, "a Tart guest Tartelet does not run a pool on is a dev guest")
        XCTAssertEqual(byName["dev-lnx-01"]?.guest, .linux, "named by its directory, wherever its library is")
        XCTAssertEqual(byName["dev-lnx-01"]?.foreign, true, "a guest in a library Tartelet does not manage is counted but never a role")
        XCTAssertEqual(byName["tools-vm"]?.foreign, true, "another tool's guest keeps its resources")
        XCTAssertEqual(byName["tools-vm"]?.guest, .other)
    }

    func testAGuestWhoseNameIsProtectedInALibraryTheLayoutDoesNotListIsProtectedToo() throws {
        let sizing = SizingInput.make(
            reading: reading(guests: .known([running("/other-library/kept-vm", .linux, 4, 8)])), machines: [],
            pools: SizingInput.Pools(counts: [:], maximums: [:], templates: [:]), history: nil, options: VMSizing.Options(),
            isProtected: { $0 == "kept-vm" }
        )
        XCTAssertEqual(sizing.guests.first?.isProtected, true)
        XCTAssertEqual(SizingInput.make(
            reading: reading(guests: .known([running("/other-library/kept-vm", .linux, 4, 8)])), machines: [],
            pools: SizingInput.Pools(counts: [:], maximums: [:], templates: [:]), history: nil, options: VMSizing.Options()
        ).guests.first?.isProtected, false)
    }

    func testPoolsAndTemplatesAreReadWithTheirSizes() throws {
        let sizing = input(reading(guests: .known([])))
        let mac = try XCTUnwrap(sizing.pools[.mac])
        XCTAssertEqual(mac.configured, 2)
        XCTAssertEqual(mac.maximum, 2)
        XCTAssertEqual(mac.template, "mac-template")
        XCTAssertEqual(mac.templateSize, VMSizing.Size(vcpus: 4, memoryBytes: 8 * gib))
        let linux = try XCTUnwrap(sizing.pools[.lnx])
        XCTAssertNil(linux.template)
        XCTAssertNil(linux.templateSize)
        XCTAssertEqual(sizing.machines.map(\.name), ["dev-mac-01"])
    }

    func testTheOverCommittedMacIsShedFromWhatTheHostReadingSays() throws {
        let committed = [ManagedGuest(name: "mac-template-1", spec: GuestSpec(os: .macOS, cpuCount: 4, memoryBytes: 16 * gib))]
        let proposal = VMSizing.recommend(input(reading(guests: .known(overCommittedGuests), committed: committed)))
        XCTAssertTrue(proposal.host.overCommitted)
        XCTAssertEqual(proposal.host.guestMemoryGiB, 74)
        XCTAssertEqual(proposal.budget.memoryCeilingGiB, 62)
        XCTAssertEqual(proposal.budget.fixedMemoryGiB, 26, "the other tool's guest and the guest in another library")
        XCTAssertLessThanOrEqual(VMSizingFixtures.proposedGuestMemoryGiB(proposal) + proposal.budget.fixedMemoryGiB, 62)
    }

    func testGuestsThatCannotBeReadAreSaidSoAndNoneIsCounted() throws {
        let proposal = VMSizing.recommend(input(reading(pressure: .normal, swap: 0, guests: .unknown("Tart did not answer"))))
        XCTAssertEqual(proposal.host.guestMemoryGiB, 0)
        XCTAssertTrue(proposal.notes.contains { $0.contains("could not be read") && $0.contains("Tart did not answer") }, "\(proposal.notes)")
    }

    // MARK: History

    private func macJob(_ id: Int, day: Int, hour: Int, minute: Int) -> SnapshotJob {
        DiagnoseSeed.snapshotJob(
            DiagnoseSeed.Job(
                id: id, workflow: "ci", pool: .macOS, created: DiagnoseSeed.at(day: day, hour: hour, minute: minute), queue: 200, duration: 600,
                cpu: [250, 280, 300], vcpus: 4, memory: 8 * gib, peakMemory: 6 * gib
            ),
            host: "Example Mac"
        )
    }

    private func snapshot(jobs: [SnapshotJob], hours: [SnapshotHostHour] = []) -> AnalyticsSnapshot {
        AnalyticsSnapshot(
            host: "Example Mac", exportedAt: DiagnoseSeed.midnight,
            coverage: SnapshotCoverage(from: DiagnoseSeed.at(day: 3, hour: 0), to: DiagnoseSeed.midnight, jobCount: jobs.count, hostSampleCount: 0),
            jobs: jobs, hostHours: hours
        )
    }

    func testAnEmptyHistoryIsNoHistory() {
        XCTAssertNil(SizingHistory.make(snapshot(jobs: []), now: DiagnoseSeed.midnight))
    }

    func testJobsBecomeAPoolsQueueWaitJobTimeArrivalsAndSize() throws {
        var jobs: [SnapshotJob] = []
        for day in 1 ... 3 {
            for hour in [14, 15] {
                for minute in [0, 10, 20, 30, 40] {
                    jobs.append(macJob(day * 1_000 + hour * 100 + minute, day: day, hour: hour, minute: minute))
                }
            }
        }
        XCTAssertEqual(jobs.first?.peakMemoryBytes, 6 * gib, "the seeded job carries its peak")
        let history = try XCTUnwrap(SizingHistory.make(snapshot(jobs: jobs), now: DiagnoseSeed.midnight))
        let pool = try XCTUnwrap(history.pools[.mac])
        XCTAssertEqual(pool.jobs, 30)
        XCTAssertEqual(pool.queueWaitP90Seconds, 200)
        XCTAssertEqual(pool.meanDurationSeconds, 600)
        XCTAssertEqual(pool.peakArrivalsPerHour, 5, "five jobs started in each hour that had any")
        XCTAssertEqual(pool.peakMemoryP90Bytes, 6 * gib)
        XCTAssertEqual(pool.jobSize, VMSizing.Size(vcpus: 4, memoryBytes: 8 * gib))
        XCTAssertNotNil(pool.cpuP90Percent)
        XCTAssertNil(history.pools[.lnx], "no Linux job ran")
        XCTAssertEqual(history.busiestHoursUTC, [14, 15])
        XCTAssertEqual(history.windowDays, 3, accuracy: 0.01)
    }

    func testArrivalsAreBucketedByWhenAJobWasQueuedNotWhenItStarted() throws {
        func job(_ id: Int, hour: Int, queue: Double) -> SnapshotJob {
            DiagnoseSeed.snapshotJob(
                DiagnoseSeed.Job(
                    id: id, workflow: "ci", pool: .macOS, created: DiagnoseSeed.at(day: 1, hour: hour, minute: 0), queue: queue, duration: 600,
                    cpu: [250], vcpus: 4, memory: 8 * gib, peakMemory: 6 * gib
                ),
                host: "Example Mac"
            )
        }
        let slow = (0 ..< 12).map { job($0, hour: 13, queue: 7_200) }
        let fast = (100 ..< 112).map { job($0, hour: 15, queue: 0) }
        let pool = try XCTUnwrap(SizingHistory.make(snapshot(jobs: slow + fast), now: DiagnoseSeed.midnight)?.pools[.mac])
        XCTAssertEqual(pool.peakArrivalsPerHour, 12, "twelve queued in hour 13 and twelve in hour 15; by start time all 24 would fall in hour 15")
        XCTAssertEqual(SizingHistory.make(snapshot(jobs: slow + fast), now: DiagnoseSeed.midnight)?.busiestHoursUTC, [13, 15])
    }

    func testHostHoursBecomeMeanUtilizationAndIdleShare() throws {
        let hours = DiagnoseSeed.hours(host: "Example Mac", busy: [14: 80, 15: 90], days: 1 ... 3)
        let history = try XCTUnwrap(SizingHistory.make(snapshot(jobs: [macJob(1, day: 1, hour: 14, minute: 0)], hours: hours), now: DiagnoseSeed.midnight))
        XCTAssertEqual(try XCTUnwrap(history.meanUtilization), 85, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(history.idleShare), 0.15, accuracy: 0.001, "idle seconds over sampled seconds")
    }

    func testAJobFromAnotherMacIsLeftOutOfThisMacsHistory() {
        var job = macJob(1, day: 1, hour: 14, minute: 0)
        job.ranHere = false
        XCTAssertNil(SizingHistory.make(snapshot(jobs: [job]), now: DiagnoseSeed.midnight))
    }

    func testTheNearestRankNinetiethPercentile() {
        XCTAssertNil(SizingHistory.percentile90([]))
        XCTAssertEqual(SizingHistory.percentile90([5]), 5)
        XCTAssertEqual(SizingHistory.percentile90(Array(1 ... 10).map(Double.init)), 9)
        XCTAssertEqual(SizingHistory.percentile90(Array(1 ... 20).map(Double.init)), 18)
    }
}
