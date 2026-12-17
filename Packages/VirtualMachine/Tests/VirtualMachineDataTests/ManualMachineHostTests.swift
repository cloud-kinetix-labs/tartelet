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
        let host = TartManualMachineHost(shell: shell, launchProcess: { _, _, _ in StubLaunch() }, activate: { _ in true })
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

    func testLaunchKeepsTheClipboardOffAndUsesTheMachinesOwnLibrary() async throws {
        let shell = RecordingShell(runHelp: "  --no-clipboard  Disable clipboard sharing")
        let launches = LaunchRecorder()
        let host = TartManualMachineHost(shell: shell, launchProcess: { launches.append($1, $2); return StubLaunch() }, activate: { _ in true })
        try await host.launch(ManualMachineID(library: "/tmp/library", name: "desk"))
        XCTAssertEqual(launches.values.map(\.arguments), [["run", "--no-clipboard", "desk"]])
        XCTAssertEqual(launches.values.first?.environment, ["TART_HOME": "/tmp/library"])
    }

    func testLaunchIsRefusedWhenTartCannotKeepTheClipboardPrivate() async throws {
        for help in ["", "  --no-graphics  Don't open a UI window"] {
            let launches = LaunchRecorder()
            let host = TartManualMachineHost(shell: RecordingShell(runHelp: help), launchProcess: { launches.append($1, $2); return StubLaunch() }, activate: { _ in true })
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
}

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

private final class StubLaunch: ManualLaunch, @unchecked Sendable {
    var exitStatus: Int32? { nil }
}
