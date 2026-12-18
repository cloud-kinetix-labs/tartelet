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
