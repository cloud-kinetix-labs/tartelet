import Foundation
import ShellData
@testable import VirtualMachineData
import XCTest

final class TartLocatorTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.appending(component: "tart-locator-\(UUID().uuidString)")

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func script(_ name: String, _ body: String) throws -> String {
        let url = root.appending(component: name)
        try Data("#!/bin/sh\n\(body)\n".utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path(percentEncoded: false))
        return url.path(percentEncoded: false)
    }

    private func locator(_ candidates: [String]) -> TartLocator {
        TartLocator(shell: ProcessShell(), candidates: candidates)
    }

    func testAShimWhoseTargetIsGoneDoesNotHideAWorkingTart() throws {
        let broken = try script("shim", "exec /nonexistent/tart.app/Contents/MacOS/tart \"$@\"")
        let working = try script("tart", "echo 2.0.0")
        XCTAssertEqual(try locator([broken, working]).locate(), working)
    }

    func testTheFirstWorkingCandidateWins() throws {
        let first = try script("first", "echo 1.0.0")
        let second = try script("second", "echo 2.0.0")
        XCTAssertEqual(try locator([first, second]).locate(), first)
    }

    func testWhenNothingAnswersTheFirstExistingCandidateIsReturnedSoItsOwnFailureIsReported() throws {
        let broken = try script("broken", "exit 126")
        let alsoBroken = try script("also-broken", "exit 1")
        XCTAssertEqual(try locator(["/missing/tart", broken, alsoBroken]).locate(), broken)
    }

    func testNoCandidateAtAllIsNotFound() {
        XCTAssertThrowsError(try locator(["/missing/one", "/missing/two"]).locate())
    }
}
