import AppKit
import ShellDomain
@testable import VirtualMachineData
import VirtualMachineDomain
import XCTest

final class ManualMachineHostTests: XCTestCase {
    func testTartListStatesAreReadAndAnUnknownStateIsNotGuessed() {
        let list = #"[{"Name":"desk","State":"running"},{"Name":"copy","State":"stopped"},{"Name":"saved","State":"suspended"}]"#
        XCTAssertEqual(ManualMachineParsing.machines(fromTartList: Data(list.utf8)), ["desk": .running, "copy": .stopped, "saved": .suspended])
        XCTAssertNil(ManualMachineParsing.machines(fromTartList: Data(#"[{"Name":"x","State":"paused"}]"#.utf8)))
    }

    func testOnlyAFolderTheFileSystemSaysIsAbsentIsDeleted() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "tartelet-gone-\(UUID().uuidString)")
        let host = TartManualMachineHost(shell: RecordingShell(), tartPath: fixtureTartPath)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let existing = folder.path(percentEncoded: false)
        let missing = folder.appending(path: "home").path(percentEncoded: false)
        let present = await host.libraryWasDeleted(existing)
        XCTAssertFalse(present)
        let emptyMountPoint = await host.libraryWasDeleted(missing)
        XCTAssertFalse(emptyMountPoint, "an empty folder where a volume would be mounted is offline, not deleted")
        let missingParent = await host.libraryWasDeleted(folder.appending(path: "volume/tart-home").path(percentEncoded: false))
        XCTAssertFalse(missingParent, "a library whose parent is gone too may be on a volume that is not mounted")
        try Data().write(to: folder.appending(path: "sibling"))
        let absent = await host.libraryWasDeleted(missing)
        XCTAssertTrue(absent)
        let offline = await host.libraryWasDeleted("/Volumes/tartelet-not-mounted-\(UUID().uuidString)/tart-home")
        XCTAssertFalse(offline, "a path on a volume that is not mounted is offline, not deleted")
        let link = folder.appending(path: "link").path(percentEncoded: false)
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: "/Volumes/tartelet-not-mounted-\(UUID().uuidString)")
        let danglingLink = await host.libraryWasDeleted(link)
        XCTAssertFalse(danglingLink, "a symlink to an unmounted volume is still there")
        try FileManager.default.removeItem(at: folder)
        let after = await host.libraryWasDeleted(existing)
        XCTAssertTrue(after)
    }

    func testAMachineIsDeletedOnlyWhenItsFolderIsGoneFromAReadableVmsFolder() async throws {
        let library = FileManager.default.temporaryDirectory.appending(path: "tartelet-machine-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: library) }
        let host = TartManualMachineHost(shell: RecordingShell(), tartPath: fixtureTartPath)
        let id = ManualMachineID(library: library.path(percentEncoded: false), name: "desk")
        let noVms = await host.machineWasDeleted(id)
        XCTAssertFalse(noVms, "without a readable vms folder nothing is known")
        try FileManager.default.createDirectory(at: library.appending(path: "vms/desk"), withIntermediateDirectories: true)
        let present = await host.machineWasDeleted(id)
        XCTAssertFalse(present)
        try FileManager.default.removeItem(at: library.appending(path: "vms/desk"))
        let gone = await host.machineWasDeleted(id)
        XCTAssertTrue(gone)
        let offline = await host.machineWasDeleted(ManualMachineID(library: "/Volumes/tartelet-not-mounted-\(UUID().uuidString)/home", name: "desk"))
        XCTAssertFalse(offline)
    }

    func testQEMUDisplayNameIsShownOnlyWhenPlain() {
        func name(_ line: String) -> String? {
            HostProbeParsing.qemuDisplayName(line.split(separator: " "))
        }
        XCTAssertEqual(name("/Apps/Desk.app/Contents/MacOS/Desk -name guest=Desktop3,debug-threads=on -accel hvf"), "Desktop3")
        XCTAssertEqual(name("qemu-system-aarch64 -name Plain-VM -m 4G"), "Plain-VM")
        XCTAssertNil(name("qemu-system-aarch64 -name process=secret -m 4G"))
        XCTAssertNil(name("qemu-system-aarch64 -name guest=/Users/someone/disk.img -m 4G"))
        XCTAssertNil(name("qemu-system-aarch64 -m 4G"))
        let processes = HostProbeParsing.virtualMachineProcesses("  42 1 /Apps/Desk.app/Contents/MacOS/Desk -name guest=Desktop3 -accel hvf -smp 6 -m 8192M\n")
        XCTAssertEqual(processes.otherGuests.first?.displayName, "Desktop3")
        XCTAssertEqual(processes.otherGuests.first?.spec.cpuCount, 6)
    }

    func testShutdownIsAskedOfTheGuestSystemAndNeverOfTart() async throws {
        let shell = RecordingShell()
        let host = TartManualMachineHost(shell: shell, tartPath: fixtureTartPath, launchProcess: { _, _, _ in StubLaunch() }, activate: { _ in .requested })
        let id = ManualMachineID(library: "/tmp/library", name: "desk")
        try await host.requestShutdown(id, os: .linux)
        try await host.requestShutdown(id, os: .macOS)
        let tartCalls = shell.calls.filter { $0.path.hasSuffix("/tart") }.map(\.arguments)
        XCTAssertEqual(tartCalls.map { Array($0.prefix(2)) }, [["exec", "desk"], ["exec", "desk"]])
        XCTAssertFalse(shell.calls.contains { $0.arguments.contains("stop") || $0.arguments.contains("kill") })
        XCTAssertEqual(shell.calls.last?.environment["TART_HOME"], "/tmp/library")
        do {
            try await host.requestShutdown(id, os: .other)
            XCTFail("an unknown system is not asked")
        } catch {}
    }

    func testShowWindowDecidesFromTheAppMacOSListsForThatProcess() {
        let regular = FakeWindowApp(isFinishedLaunching: true, activationPolicy: .regular)
        var requested: [ObjectIdentifier] = []
        func decide(_ app: FakeWindowApp?, accepts: Bool = true) -> TartManualMachineHost.WindowActivation {
            TartManualMachineHost.windowActivation(of: app) { requested.append(ObjectIdentifier($0)); return accepts }
        }
        XCTAssertEqual(decide(nil), .notInThisSession)
        XCTAssertEqual(decide(FakeWindowApp(isFinishedLaunching: false, activationPolicy: .prohibited)), .stillOpening)
        XCTAssertEqual(decide(FakeWindowApp(isFinishedLaunching: true, activationPolicy: .prohibited)), .withoutWindow)
        XCTAssertEqual(decide(FakeWindowApp(isFinishedLaunching: true, activationPolicy: .accessory)), .withoutWindow)
        XCTAssertTrue(requested.isEmpty, "only a regular, launched app is ever asked to come forward")
        XCTAssertEqual(decide(regular), .requested)
        XCTAssertEqual(decide(regular), .requested, "a repeated Show asks again")
        XCTAssertEqual(decide(regular, accepts: false), .declined)
        XCTAssertEqual(requested, Array(repeating: ObjectIdentifier(regular), count: 3))
        let reasons = [.notInThisSession, .stillOpening, .withoutWindow, .declined].map { TartManualMachineHost.WindowActivation.reason($0)(for: "desk") }
        XCTAssertEqual(Set(reasons).count, 4, "each outcome has its own explanation")
        XCTAssertFalse(reasons[0].contains("without a window"), "an unlisted process is not reported as a guest without a desktop")
    }

    func testShutdownAnswersAreReadOnlyFromTheMarkedLine() {
        XCTAssertEqual(TartManualMachineHost.ShutdownAnswer(output: "noise\ntartelet-shutdown: accepted\n"), .accepted)
        XCTAssertEqual(TartManualMachineHost.ShutdownAnswer(output: "tartelet-shutdown: busy"), .busy)
        XCTAssertEqual(TartManualMachineHost.ShutdownAnswer(output: "tartelet-shutdown: denied\n"), .denied)
        XCTAssertNil(TartManualMachineHost.ShutdownAnswer(output: "accepted"))
        XCTAssertNil(TartManualMachineHost.ShutdownAnswer(output: ""))
    }

    func testLaunchKeepsTheClipboardOffAndUsesTheMachinesOwnLibrary() async throws {
        let shell = RecordingShell(runHelp: "  --no-clipboard  Disable clipboard sharing")
        let launches = LaunchRecorder()
        let host = TartManualMachineHost(
            shell: shell,
            tartPath: fixtureTartPath,
            launchProcess: { launches.append($1, $2); return StubLaunch() },
            activate: { _ in .requested }
        )
        try await host.launch(ManualMachineID(library: "/tmp/library", name: "desk"))
        XCTAssertEqual(launches.values.map(\.arguments), [["run", "--no-clipboard", "desk"]])
        XCTAssertEqual(launches.values.first?.environment, ["TART_HOME": "/tmp/library"])
    }

    func testLaunchIsRefusedWhenTartCannotKeepTheClipboardPrivate() async throws {
        for help in ["", "  --no-graphics  Don't open a UI window"] {
            let launches = LaunchRecorder()
            let host = TartManualMachineHost(
                shell: RecordingShell(runHelp: help),
                tartPath: fixtureTartPath,
                launchProcess: { launches.append($1, $2); return StubLaunch() },
                activate: { _ in .requested }
            )
            do {
                _ = try await host.launch(ManualMachineID(library: "/tmp/library", name: "desk"))
                XCTFail("a launch that could share the clipboard must be refused")
            } catch {
                XCTAssertEqual(error as? ManualMachineError, .clipboardCannotBeDisabled)
            }
            XCTAssertEqual(launches.values.count, 0)
        }
    }

    func testStoreRoundTripsReferencesAndDismissals() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString).appending(path: "machines.json")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let store = FileManualMachineStore(fileURL: url)
        XCTAssertEqual(try store.load(), ManualMachineList())
        let list = ManualMachineList(
            references: [ManualMachineReference(id: ManualMachineID(library: "/a", name: "x"), ownership: .persistentCopy)],
            dismissed: [ManualMachineID(library: "/b", name: "x")]
        )
        try store.save(list)
        XCTAssertEqual(try store.load(), list)
    }

    /// One command the process `tart exec` runs in was asked to run.
    private struct Asked: Equatable {
        var executable: String
        var arguments: [String]
        var environment: [String: String]
        var command: GuestCommand
    }

    /// The process `tart exec` runs in, which writes down what it is asked, so no guest is needed.
    private final class GuestCommands: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: [Asked] = []
        var answer = GuestCommandResult(exitCode: 0)
        var failure: Error?

        func run(
            _ executable: String, _ arguments: [String], _ environment: [String: String], _ command: GuestCommand
        ) async throws -> GuestCommandResult {
            lock.withLock {
                stored.append(Asked(executable: executable, arguments: arguments, environment: environment, command: command))
            }
            if let failure {
                throw failure
            }
            return answer
        }

        var calls: [Asked] {
            lock.withLock { stored }
        }
    }

    func testExecRunsTheCommandAsGivenThroughTartInTheMachinesOwnLibrary() async throws {
        let process = GuestCommands()
        process.answer = GuestCommandResult(exitCode: 3, stdout: "out", stderr: "err", stderrTruncated: true)
        let host = TartManualMachineHost(shell: RecordingShell(), tartPath: fixtureTartPath, guestCommandProcess: process.run)
        let desk = ManualMachineID(library: "/tmp/library", name: "desk")
        let answer = try await host.exec(desk, GuestCommand(arguments: ["/bin/echo", "a b", "-n", "--", "$HOME"], timeout: .seconds(9)))
        XCTAssertEqual(answer, process.answer, "the command's own exit code and outputs are the answer")
        let first = try XCTUnwrap(process.calls.first)
        XCTAssertEqual(first.executable, fixtureTartPath)
        XCTAssertEqual(first.arguments, ["exec", "desk", "/bin/echo", "a b", "-n", "--", "$HOME"], "as given, after the VM: no shell, no --")
        XCTAssertEqual(first.environment, ["TART_HOME": "/tmp/library"], "the machine's own library, as the list and the start use it")
        XCTAssertEqual(first.command.timeout, .seconds(9))

        _ = try await host.exec(desk, GuestCommand(arguments: ["cat"], timeout: .seconds(5), standardInput: Data("x".utf8)))
        XCTAssertEqual(process.calls.last?.arguments, ["exec", "-i", "desk", "cat"], "standard input is attached only when there is any")
        XCTAssertEqual(process.calls.last?.command.standardInput, Data("x".utf8))

        _ = try await host.exec(desk, GuestCommand(arguments: ["id", "-un"], user: "admin", timeout: .seconds(5)))
        XCTAssertEqual(
            process.calls.last?.arguments, ["exec", "desk", "sudo", "-H", "-n", "-u", "admin", "--", "id", "-un"],
            "another user is asked of the guest's sudo, which never prompts"
        )
    }

    func testExecTellsWhatTartSaysOfACommandThatNeverRanFromWhatTheCommandPrinted() {
        let desk = "desk"
        func failure(_ result: GuestCommandResult) -> GuestCommandError? {
            TartManualMachineHost.failure(behind: result, name: desk)
        }
        XCTAssertEqual(failure(GuestCommandResult(exitCode: 125))?.code, .guestAgent, "125 with nothing at all is the agent's own")
        let away = GuestCommandResult(
            exitCode: 1, stderr: "Failed to connect to the VM using its control socket: connectToSocket: code = -1, is the Tart Guest Agent running?\n"
        )
        XCTAssertEqual(failure(away)?.code, .guestAgent)
        XCTAssertEqual(failure(GuestCommandResult(exitCode: 2, stderr: "VM \"desk\" is not running\n"))?.code, .notRunning)
        XCTAssertEqual(failure(GuestCommandResult(exitCode: 2, stderr: "the specified VM \"desk\" does not exist\n"))?.code, .missing)
        for ran in [
            GuestCommandResult(exitCode: 125, stderr: "usage: my-tool needs an argument\n"),
            GuestCommandResult(exitCode: 125, stdout: "partial output"),
            GuestCommandResult(exitCode: 2, stdout: "a line", stderr: "VM \"desk\" is not running\n"),
            GuestCommandResult(exitCode: 2, stderr: "VM \"other\" is not running\n"),
            GuestCommandResult(exitCode: 1, stderr: "Error: of the command's own")
        ] {
            XCTAssertNil(failure(ran), "a command that printed something ran, whatever it exited with: \(ran)")
        }
        XCTAssertTrue(failure(GuestCommandResult(exitCode: 125))?.message.contains("give its full path in the guest") == true)
    }

    func testExecReportsATimeoutAndATartThatCouldNotRun() async throws {
        for (thrown, code) in [
            (GuestCommandProcessError.timedOut as Error, GuestCommandError.Code.timedOut),
            (GuestCommandProcessError.couldNotRun("posix_spawn failed"), .tart)
        ] {
            let process = GuestCommands()
            process.failure = thrown
            let host = TartManualMachineHost(shell: RecordingShell(), tartPath: fixtureTartPath, guestCommandProcess: process.run)
            do {
                _ = try await host.exec(ManualMachineID(library: "/tmp/library", name: "desk"), GuestCommand(arguments: ["true"], timeout: .seconds(9)))
                XCTFail("\(code) is reported")
            } catch let error as GuestCommandError {
                XCTAssertEqual(error.code, code, error.message)
                if code == .timedOut {
                    XCTAssertTrue(error.message.contains("within 9 s"), error.message)
                    XCTAssertTrue(error.message.contains("may still be running in desk"), error.message)
                }
            }
        }
    }

}

private let fixtureTartPath = "/opt/test/bin/tart"

private final class RecordingShell: Shell, @unchecked Sendable {
    struct Call {
        var path: String
        var arguments: [String]
        var environment: [String: String]
    }

    private let lock = NSLock()
    private var recorded: [Call] = []
    private let runHelp: String

    init(runHelp: String = "") {
        self.runHelp = runHelp
    }

    var calls: [Call] {
        lock.withLock { recorded }
    }

    func runExecutable(atPath executablePath: String, withArguments arguments: [String], environment: [String: String]) async throws -> String {
        lock.withLock { recorded.append(Call(path: executablePath, arguments: arguments, environment: environment)) }
        if executablePath == "/usr/bin/which" || executablePath.hasSuffix("/sh") || executablePath.hasSuffix("/zsh") {
            return "/opt/test/bin/tart\n"
        }
        if arguments.first == "exec" {
            return "tartelet-shutdown: accepted\n"
        }
        return arguments == ["run", "--help"] ? runHelp : ""
    }
}

private final class LaunchRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [(arguments: [String], environment: [String: String])] = []

    var values: [(arguments: [String], environment: [String: String])] {
        lock.withLock { stored }
    }

    func append(_ arguments: [String], _ environment: [String: String]) {
        lock.withLock { stored.append((arguments, environment)) }
    }
}

private final class FakeWindowApp: TartWindowApplication {
    let isFinishedLaunching: Bool
    let activationPolicy: NSApplication.ActivationPolicy

    init(isFinishedLaunching: Bool, activationPolicy: NSApplication.ActivationPolicy) {
        self.isFinishedLaunching = isFinishedLaunching
        self.activationPolicy = activationPolicy
    }
}

private final class StubLaunch: ManualLaunch, @unchecked Sendable {
    var exitStatus: Int32? { nil }
}
