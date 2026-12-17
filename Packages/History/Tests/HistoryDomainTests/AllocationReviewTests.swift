@testable import HistoryDomain
import VirtualMachineDomain
import XCTest

@MainActor
final class AllocationReviewTests: XCTestCase {
    private final class Host {
        var counts = RunnerMix(macOS: 1, linux: 5)
        var capacity = SyntheticHistory.capacity()
        var saves: [RunnerMix] = []
        var failSave = false
    }

    private struct SaveFailed: LocalizedError {
        var errorDescription: String? { "disk full" }
    }

    private func review(_ host: Host, ledger: JobHistoryLedger = SyntheticHistory.ledger()) -> AllocationReview {
        AllocationReview(
            history: { AllocationHistory(ledger: ledger, now: SyntheticHistory.end) },
            currentCounts: { host.counts },
            limits: { SyntheticHistory.limits },
            readCapacity: { host.capacity },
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
