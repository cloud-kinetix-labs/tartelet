@testable import SettingsUI
import VirtualMachineDomain
import XCTest

final class CapacityReadingStateTests: XCTestCase {
    private func reading() async throws -> HostCapacityReading {
        let admission = HostCapacityAdmission(snapshotProvider: ExampleHostSnapshots(), logger: SilentLogger())
        return try await admission.read(templates: [:])
    }

    func testAFailedReadKeepsTheReadingAnOpenSheetShows() async throws {
        let state = CapacityReadingState.read(try await reading())
        XCTAssertEqual(state.afterFailedRead("tart did not answer", sheetIsOpen: true), state)
    }

    func testAFailedReadIsReportedWhenNoSheetIsOpenOrNothingWasRead() async throws {
        let state = CapacityReadingState.read(try await reading())
        XCTAssertEqual(state.afterFailedRead("tart did not answer", sheetIsOpen: false), .failed("tart did not answer"))
        XCTAssertEqual(CapacityReadingState.reading.afterFailedRead("tart did not answer", sheetIsOpen: true), .failed("tart did not answer"))
    }
}
