@testable import VirtualMachineData
import XCTest

final class TartRunArgumentsTests: XCTestCase {
    private let cache = URL(fileURLWithPath: "/example/.tart/cache")

    func testRunnerGuestsGetNoClipboardWhenTartOffersIt() {
        let help = "  --no-audio  Disable audio.\n  --no-clipboard          Disable clipboard sharing between host and guest.\n"
        XCTAssertEqual(
            Tart.runArguments(name: "runner-1", cacheFolder: cache, runHelp: help, extraOptions: nil),
            ["run", "--dir=cache:/example/.tart/cache", "--no-clipboard", "runner-1"]
        )
    }

    func testATartWithoutTheOptionStillStartsTheGuest() {
        XCTAssertEqual(
            Tart.runArguments(name: "runner-1", cacheFolder: cache, runHelp: nil, extraOptions: "--no-graphics"),
            ["run", "--dir=cache:/example/.tart/cache", "--no-graphics", "runner-1"]
        )
    }
}
