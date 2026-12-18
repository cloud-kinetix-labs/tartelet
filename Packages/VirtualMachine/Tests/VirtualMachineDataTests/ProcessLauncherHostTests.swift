import Foundation
import VirtualMachineData
import VirtualMachineDomain
import XCTest

final class ProcessLauncherHostTests: XCTestCase {
    func testACommandRunsInAShellAndReturnsItsExitStatusAndBothStreams() async throws {
        let result = try await ProcessLauncherHost().run("echo to-out; echo to-err >&2; exit 3", timeout: .seconds(10))
        XCTAssertEqual(result.exitStatus, 3)
        XCTAssertTrue(result.output.contains("to-out"))
        XCTAssertTrue(result.output.contains("to-err"))
        XCTAssertEqual(result.lastLine, "to-err")
    }

    func testACommandOutlastingItsTimeoutIsEndedAndReportedAsTimedOut() async throws {
        let started = ContinuousClock.now
        do {
            _ = try await ProcessLauncherHost().run("sleep 30", timeout: .milliseconds(200))
            XCTFail("a command that outlasts its timeout must not return")
        } catch let error as LauncherCommandError {
            XCTAssertEqual(error, .timedOut)
        }
        XCTAssertLessThan(ContinuousClock.now - started, .seconds(10))
    }

    func testOnlyTheTailOfALongOutputIsKept() async throws {
        let script = "i=0; while [ $i -lt 5000 ]; do echo line-$i; i=$((i+1)); done"
        let result = try await ProcessLauncherHost().run(script, timeout: .seconds(20))
        XCTAssertLessThanOrEqual(result.output.utf8.count, 8 << 10)
        XCTAssertEqual(result.lastLine, "line-4999")
    }

    // A status command answers on its first line and may print a long report after it.
    func testALongOutputStillKeepsItsFirstLineForTheStatusToBeRead() async throws {
        let script = "echo running; i=0; while [ $i -lt 5000 ]; do echo detail-$i; i=$((i+1)); done"
        let result = try await ProcessLauncherHost().run(script, timeout: .seconds(20))
        XCTAssertEqual(LauncherStatus.state(exitStatus: result.exitStatus, output: result.output), .running)
        XCTAssertEqual(result.lastLine, "detail-4999")
        XCTAssertLessThanOrEqual(result.output.utf8.count, 8 << 10)
    }

    func testACharacterCutInTwoDoesNotEmptyTheOutput() async throws {
        let script = "i=0; while [ $i -lt 4000 ]; do printf 'é'; i=$((i+1)); done; echo; echo done"
        let result = try await ProcessLauncherHost().run(script, timeout: .seconds(20))
        XCTAssertEqual(result.lastLine, "done")
    }

    func testABackgroundHelperThatOutlivesTheCommandDoesNotHoldItOpen() async throws {
        let started = ContinuousClock.now
        let result = try await ProcessLauncherHost().run("sleep 4 & echo started", timeout: .seconds(20))
        XCTAssertEqual(result.exitStatus, 0)
        XCTAssertEqual(result.lastLine, "started")
        XCTAssertLessThan(ContinuousClock.now - started, .seconds(3))
    }

    func testTheLaunchersUsualFolderIsOnPATHAndAMissingCommandIsAnExitStatusNotACrash() async throws {
        let host = ProcessLauncherHost(environment: ["PATH": "/usr/bin:/bin"], home: "/example/profile")
        let path = try await host.run("echo $PATH", timeout: .seconds(10))
        XCTAssertTrue(path.output.hasPrefix("/example/profile/.local/bin:"))
        let missing = try await host.run("no-such-launcher up", timeout: .seconds(10))
        XCTAssertEqual(missing.exitStatus, 127)
    }

    func testLauncherVMsRoundTripThroughTheirOwnFile() throws {
        let name = "tartelet-launchers-\(UUID().uuidString)"
        let directory = FileManager.default.temporaryDirectory.appending(path: name)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = FileLauncherMachineStore(fileURL: directory.appending(path: "ManualMachines/launchers.json"))
        XCTAssertEqual(try store.load(), [])
        let machine = LauncherMachine(
            name: "example-vm", startCommand: "vm-launcher up", stopCommand: "vm-launcher down",
            statusCommand: "vm-launcher status", cpuCount: 4, memoryBytes: 8 << 30
        )
        try store.save([machine])
        XCTAssertEqual(try store.load(), [machine])
        try Data("not json".utf8).write(to: directory.appending(path: "ManualMachines/launchers.json"))
        XCTAssertThrowsError(try store.load())
    }

    func testAFileWrittenBeforeGuestNamesExistedStillLoadsAndAGuestNameRoundTrips() throws {
        let name = "tartelet-launchers-\(UUID().uuidString)"
        let directory = FileManager.default.temporaryDirectory.appending(path: name)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appending(path: "launchers.json")
        let old = #"[{"name":"a","startCommand":"s","stopCommand":"t","statusCommand":"u","#
            + #""cpuCount":2,"memoryBytes":1024}]"#
        try Data(old.utf8).write(to: file)
        let store = FileLauncherMachineStore(fileURL: file)
        XCTAssertNil(try store.load().first?.guestName)
        var named = try XCTUnwrap(store.load().first)
        named.guestName = "Example"
        try store.save([named])
        XCTAssertEqual(try store.load().first?.guestName, "Example")
    }
}
