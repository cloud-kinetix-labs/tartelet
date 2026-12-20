@testable import HistoryDomain
import VirtualMachineDomain
import XCTest

@MainActor
final class AllocationReviewTests: XCTestCase {
    @MainActor
    private final class Host {
        var counts = RunnerMix(macOS: 1, linux: 5)
        var capacity = SyntheticHistory.capacity()
        var saves: [RunnerMix] = []
        var failSave = false
        var ledger = SyntheticHistory.ledger()
        var limits = SyntheticHistory.limits
        var now = SyntheticHistory.end
        var holdsCapacityReads = false
        var heldRead: CheckedContinuation<Void, Never>?

        func readCapacity() async -> AllocationCapacity {
            if holdsCapacityReads {
                await withCheckedContinuation { continuation in
                    precondition(heldRead == nil)
                    heldRead = continuation
                }
            }
            return capacity
        }

        func waitForHeldRead() async {
            while heldRead == nil {
                await Task.yield()
            }
        }

        func releaseHeldRead() {
            heldRead?.resume()
            heldRead = nil
        }
    }

    private struct SaveFailed: LocalizedError {
        var errorDescription: String? { "disk full" }
    }

    private func review(_ host: Host, ledger: JobHistoryLedger? = nil) -> AllocationReview {
        if let ledger {
            host.ledger = ledger
        }
        return AllocationReview(
            history: { AllocationHistory(ledger: host.ledger, now: host.now) },
            currentCounts: { host.counts },
            limits: { host.limits },
            readCapacity: {
                await host.readCapacity()
            },
            save: { mix in
                if host.failSave {
                    throw SaveFailed()
                }
                host.saves.append(mix)
                host.counts = mix
            }
        )
    }

    func testSaveWritesBothCountsOnceAfterRevalidating() async throws {
        let host = Host()
        let model = review(host)
        await model.replay()
        await model.review()
        guard case let .reviewing(_, details) = model.phase else {
            return XCTFail("\(model.phase)")
        }
        XCTAssertEqual(details.currentFit.requirements?.cpuCores, 13)
        XCTAssertEqual(details.proposedFit.requirements?.cpuCores, 14)
        XCTAssertTrue(details.canSave)
        XCTAssertEqual(host.saves, [], "reviewing saves nothing")

        await model.confirm()

        XCTAssertEqual(host.saves, [RunnerMix(macOS: 2, linux: 4)])
        XCTAssertEqual(model.phase, .saved(RunnerMix(macOS: 2, linux: 4)))
    }

    func testCancelKeepsBothCounts() async {
        let host = Host()
        let model = review(host)
        await model.replay()
        await model.review()
        model.cancel()
        XCTAssertEqual(host.saves, [])
        XCTAssertEqual(host.counts, RunnerMix(macOS: 1, linux: 5))
        guard case .advised = model.phase else {
            return XCTFail("\(model.phase)")
        }
    }

    func testCancellingWhileConfirmReadsTheHostSavesNothing() async {
        let host = Host()
        let model = review(host)
        await model.replay()
        await model.review()
        host.holdsCapacityReads = true
        let confirming = Task { await model.confirm() }
        await host.waitForHeldRead()
        model.cancel()
        host.releaseHeldRead()
        await confirming.value
        XCTAssertEqual(host.saves, [])
        guard case .advised = model.phase else {
            return XCTFail("\(model.phase)")
        }
    }

    func testClosingWhileReviewReadsTheHostStaysClosed() async {
        let host = Host()
        let model = review(host)
        await model.replay()
        host.holdsCapacityReads = true
        let reviewing = Task { await model.review() }
        await host.waitForHeldRead()
        model.close()
        host.releaseHeldRead()
        await reviewing.value
        XCTAssertEqual(model.phase, .idle)
    }

    func testFailedSaveExplainsAndStaysInReview() async {
        let host = Host()
        host.failSave = true
        let model = review(host)
        await model.replay()
        await model.review()
        await model.confirm()
        XCTAssertEqual(host.counts, RunnerMix(macOS: 1, linux: 5))
        XCTAssertEqual(model.problem, "The counts were not saved: disk full")
        guard case .reviewing = model.phase else {
            return XCTFail("\(model.phase)")
        }
    }

    func testCapacityChangeBeforeSavingBlocksIt() async {
        let host = Host()
        let model = review(host)
        await model.replay()
        await model.review()
        host.capacity = SyntheticHistory.capacity(vmFreeBytes: 130 << 30)
        await model.confirm()
        XCTAssertEqual(host.saves, [])
        guard case let .reviewing(_, details) = model.phase else {
            return XCTFail("\(model.phase)")
        }
        XCTAssertFalse(details.canSave)
        XCTAssertTrue(details.blocker?.hasPrefix("The suggestion no longer fits this host.") == true, details.blocker ?? "")
    }

    func testCountsChangedSinceTheReplayMakeTheSuggestionStale() async {
        let host = Host()
        let model = review(host)
        await model.replay()
        await model.review()
        host.counts = RunnerMix(macOS: 1, linux: 3)
        await model.confirm()
        XCTAssertEqual(host.saves, [])
        guard case let .reviewing(_, details) = model.phase else {
            return XCTFail("\(model.phase)")
        }
        XCTAssertEqual(details.blocker, "The saved counts changed to 1 macOS, 3 Linux after the replay. Replay again before saving.")
    }

    func testHistoryImportedSinceTheReplayMakesTheSuggestionStale() async {
        let host = Host()
        let model = review(host)
        await model.replay()
        await model.review()
        let reimported = DateInterval(start: SyntheticHistory.end.addingTimeInterval(-86_400), end: SyntheticHistory.end)
        host.ledger.apply(JobImport(date: SyntheticHistory.end.addingTimeInterval(1), jobs: [], covered: ["example-org/app": reimported], outcome: .complete))
        await model.confirm()
        XCTAssertEqual(host.saves, [])
        guard case let .reviewing(_, details) = model.phase else {
            return XCTFail("\(model.phase)")
        }
        XCTAssertEqual(details.blocker, "The history changed after the replay. Replay again before saving.")
    }

    func testTimePassingWithoutAnImportKeepsTheSuggestionSaveable() async {
        let host = Host()
        let model = review(host)
        await model.replay()
        host.now += 60
        await model.review()
        guard case let .reviewing(_, details) = model.phase else {
            return XCTFail("\(model.phase)")
        }
        XCTAssertNil(details.blocker)
        host.now += 60
        await model.confirm()
        XCTAssertEqual(host.saves, [RunnerMix(macOS: 2, linux: 4)])
    }

    func testASuggestionOutsideTheCountsAPoolAllowsNowCannotBeSaved() async {
        let host = Host()
        let model = review(host)
        await model.replay()
        await model.review()
        host.limits[.macOS] = 0 ... 1
        await model.confirm()
        XCTAssertEqual(host.saves, [])
        guard case let .reviewing(_, details) = model.phase else {
            return XCTFail("\(model.phase)")
        }
        XCTAssertEqual(details.blocker, "The suggestion is outside the counts each pool allows now. Replay again before saving.")
    }

    func testWithheldAdviceHasNothingToReview() async {
        let host = Host()
        let model = review(host, ledger: SyntheticHistory.ledger(linuxExtraWait: 987))
        await model.replay()
        await model.review()
        guard case let .advised(advice) = model.phase else {
            return XCTFail("\(model.phase)")
        }
        XCTAssertNil(advice.suggestion)
        await model.confirm()
        XCTAssertEqual(host.saves, [])
    }
}
