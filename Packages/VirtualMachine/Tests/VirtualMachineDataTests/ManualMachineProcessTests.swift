import ShellData
@testable import VirtualMachineData
@testable import VirtualMachineDomain
import XCTest

/// Drives the real process boundary — ProcessShell, a detached `tart run`, `ps` and `lsof` matching, the file store —
/// against a compiled stand-in for Tart in a temporary library. No real guest, window or clipboard is touched.
@MainActor
final class ManualMachineProcessTests: XCTestCase {
    private var directory: URL!
    private var fixturePIDs: [Int32] = []

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appending(path: "tartelet-manual-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory.appending(path: "home/vms/base"), withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: directory.appending(path: "home/vms/base/config.json"))
        try Data(Self.source.utf8).write(to: directory.appending(path: "fake-tart.c"))
        let compiler = Process()
        compiler.executableURL = URL(fileURLWithPath: "/usr/bin/cc")
        compiler.arguments = ["-o", directory.appending(path: "bin/tart").path(percentEncoded: false), directory.appending(path: "fake-tart.c").path(percentEncoded: false)]
        try FileManager.default.createDirectory(at: directory.appending(path: "bin"), withIntermediateDirectories: true)
        try compiler.run()
        compiler.waitUntilExit()
        try XCTSkipUnless(compiler.terminationStatus == 0, "no C compiler for the Tart fixture")
    }

    override func tearDownWithError() throws {
        for pid in fixturePIDs {
            kill(pid, SIGTERM)
        }
        try? FileManager.default.removeItem(at: directory)
    }

    func testLaunchOpenShutdownReloadAndAnImmediateExitThroughRealProcesses() async throws {
        let home = directory.appending(path: "home").path(percentEncoded: false)
        let activations = Activations()
        let host = TartManualMachineHost(
            shell: ProcessShell(),
            tartPath: directory.appending(path: "bin/tart").path(percentEncoded: false),
            activate: { activations.append($0); return .requested }
        )
        let storeURL = directory.appending(path: "machines.json")
        let admission = CountingAdmission()
        func make() -> ManualMachines {
            ManualMachines(
                host: host, store: FileManualMachineStore(fileURL: storeURL), admission: admission,
                selectedLibrary: { home }, reservedNames: { [] }, startTimeout: .seconds(10), pollInterval: .milliseconds(50)
            )
        }
        let machines = make()
        try await machines.createCopy(of: "base", named: "desk")
        try await machines.createCopy(of: "base", named: "broken")
        try Data().write(to: directory.appending(path: "home/vms/broken/exit-now"))
        let desk = ManualMachineID(library: home, name: "desk")
        let broken = ManualMachineID(library: home, name: "broken")

        do {
            try await machines.start(broken)
            XCTFail("a tart run that exits at once is not a started guest")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("status 3"), error.localizedDescription)
        }
        XCTAssertEqual(machines.machine(broken)?.state, .stopped)
        XCTAssertEqual(admission.held, [])

        try await machines.start(desk)
        XCTAssertEqual(machines.machine(desk)?.state, .running)
        XCTAssertEqual(admission.held, [])
        let running = await host.runningGuests().tart
        XCTAssertEqual(running.filter { $0 == desk }.count, 1, "ps and lsof match the launched guest to its library")

        // The app the operator runs scans the same processes, so a stand-in guest here must never become a saved row there.
        let operatorsLibrary = directory.appending(path: "operator-library")
        try FileManager.default.createDirectory(at: operatorsLibrary, withIntermediateDirectories: true)
        let operatorsApp = ManualMachines(
            host: host, store: FileManualMachineStore(fileURL: directory.appending(path: "operator.json")), admission: CountingAdmission(),
            selectedLibrary: { operatorsLibrary.path(percentEncoded: false) }, reservedNames: { [] }
        )
        await operatorsApp.refresh()
        // Other Tart guests may really be running on this Mac, such as a CI guest; only the stand-in's library is ours.
        XCTAssertFalse(operatorsApp.machines.contains { $0.id == desk }, "a guest in a temporary library is not adopted by another app")

        try await machines.open(desk)
        try await machines.open(desk)
        XCTAssertEqual(activations.values.count, 2)
        XCTAssertEqual(Set(activations.values).count, 1, "repeated Open brings forward the same process")
        fixturePIDs = activations.values

        try installGuestStubs(for: "desk", flags: ["polkit-denies", "sudo-denied"])
        do {
            try await machines.requestShutdown(desk)
            XCTFail("a refused request is reported")
        } catch {
            XCTAssertEqual(error as? ManualMachineError, .shutdownNotAccepted(TartManualMachineHost.ShutdownAnswer.denied.reason))
        }
        XCTAssertEqual(machines.machine(desk)?.state, .running)
        XCTAssertEqual(kill(activations.values[0], 0), 0, "a refused shutdown leaves the process running")

        try FileManager.default.removeItem(at: directory.appending(path: "home/vms/desk/sudo-denied"))
        let outcome = try await machines.requestShutdown(desk)
        XCTAssertEqual(outcome, .stopped)
        try await waitUntil { kill(activations.values[0], 0) != 0 }

        let reloaded = make()
        await reloaded.refresh()
        XCTAssertEqual(Set(reloaded.machines.filter { $0.id.library == ManualMachineID.standardized(home) }.map(\.id.name)), ["desk", "broken"])
        XCTAssertEqual(reloaded.machine(desk)?.state, .stopped)
    }

    /// The trial's Linux guest: the Tart agent runs unprivileged, so polkit refuses `systemctl poweroff`, while the standard
    /// user may shut down through `sudo -n`. The guest request runs in a real /bin/sh whose PATH holds only these stubs, so a
    /// real sudo or systemctl can never run, and every call is logged by the stubs themselves.
    func testLinuxShutdownUsesTheGuestsNoninteractivePermissionAndNeverBypassesInhibitors() async throws {
        let home = directory.appending(path: "home").path(percentEncoded: false)
        let host = TartManualMachineHost(shell: ProcessShell(), tartPath: directory.appending(path: "bin/tart").path(percentEncoded: false))
        let cases = [
            GuestExample(flags: ["polkit-denies"], answer: .accepted, calls: ["user systemctl", "root systemctl"]),
            GuestExample(flags: [], answer: .accepted, calls: ["user systemctl"]),
            GuestExample(flags: ["inhibited"], answer: .busy, calls: ["user systemctl"]),
            // systemctl lists inhibitor locks before it asks logind, so a busy guest is never retried through sudo.
            GuestExample(flags: ["polkit-denies", "inhibited"], answer: .busy, calls: ["user systemctl"]),
            GuestExample(flags: ["polkit-denies", "sudo-denied"], answer: .denied, calls: ["user systemctl", "sudo denied"])
        ]
        for (index, example) in cases.enumerated() {
            let name = "guest\(index)"
            try FileManager.default.createDirectory(at: directory.appending(path: "home/vms/\(name)"), withIntermediateDirectories: true)
            try Data("running".utf8).write(to: directory.appending(path: "home/vms/\(name)/state"))
            try installGuestStubs(for: name, flags: example.flags)
            let id = ManualMachineID(library: home, name: name)
            do {
                try await host.requestShutdown(id, os: .linux)
                XCTAssertEqual(example.answer, .accepted, "\(example.flags)")
            } catch {
                XCTAssertEqual(error as? ManualMachineError, .unavailable(example.answer.reason), "\(example.flags)")
            }
            let calls = try String(contentsOf: directory.appending(path: "home/vms/\(name)/calls"), encoding: .utf8)
                .split(separator: "\n").map(String.init)
            XCTAssertEqual(calls.map { $0.components(separatedBy: " ").prefix(2).joined(separator: " ") }, example.calls, "\(example.flags)")
            for call in calls where call.contains("systemctl") {
                XCTAssertTrue(call.hasSuffix("systemctl --no-ask-password --check-inhibitors=yes poweroff"), call)
            }
            let state = try String(contentsOf: directory.appending(path: "home/vms/\(name)/state"), encoding: .utf8)
            XCTAssertEqual(state, example.answer == .accepted ? "stopped" : "running", "\(example.flags)")
        }
    }

    /// The trial's Show Window ran from a session where macOS lists no app for the guest's process. The real AppKit lookup
    /// of a plain process (the Tart stand-in has no window server connection) must say so, not claim the guest has no window.
    func testShowWindowFromAProcessMacOSDoesNotListNamesTheSessionNotAMissingDesktop() async throws {
        let home = directory.appending(path: "home").path(percentEncoded: false)
        let host = TartManualMachineHost(shell: ProcessShell(), tartPath: directory.appending(path: "bin/tart").path(percentEncoded: false))
        let machines = ManualMachines(
            host: host, store: FileManualMachineStore(fileURL: directory.appending(path: "machines.json")), admission: CountingAdmission(),
            selectedLibrary: { home }, reservedNames: { [] }, startTimeout: .seconds(10), pollInterval: .milliseconds(50)
        )
        try await machines.createCopy(of: "base", named: "desk")
        let desk = ManualMachineID(library: home, name: "desk")
        try await machines.start(desk)
        defer { try? Data("stopped".utf8).write(to: directory.appending(path: "home/vms/desk/state")) }
        do {
            try await machines.open(desk)
            XCTFail("a process macOS does not list cannot be brought forward")
        } catch {
            XCTAssertEqual(error as? ManualMachineError, .unavailable(TartManualMachineHost.WindowActivation.notInThisSession.reason(for: "desk")))
        }
        let stillRunning = await host.runningGuests().tart.filter { $0 == desk }
        XCTAssertEqual(stillRunning.count, 1, "the guest keeps running and nothing else is started")
    }

    /// Every outcome of a Show Window request on the one matching process, scripted so no real app is activated.
    func testShowWindowReportsEachOutcomeForTheOneMatchingProcess() async throws {
        let home = directory.appending(path: "home").path(percentEncoded: false)
        let outcomes: [TartManualMachineHost.WindowActivation] = [.requested, .requested, .stillOpening, .withoutWindow, .declined, .notInThisSession]
        let script = ScriptedActivations(outcomes)
        let tartPath = directory.appending(path: "bin/tart").path(percentEncoded: false)
        let host = TartManualMachineHost(shell: ProcessShell(), tartPath: tartPath, activate: script.next)
        let machines = ManualMachines(
            host: host, store: FileManualMachineStore(fileURL: directory.appending(path: "machines.json")), admission: CountingAdmission(),
            selectedLibrary: { home }, reservedNames: { [] }, startTimeout: .seconds(10), pollInterval: .milliseconds(50)
        )
        try await machines.createCopy(of: "base", named: "desk")
        let desk = ManualMachineID(library: home, name: "desk")
        try await machines.start(desk)
        defer { try? Data("stopped".utf8).write(to: directory.appending(path: "home/vms/desk/state")) }
        var errors: [ManualMachineError?] = []
        for _ in outcomes {
            do {
                try await machines.open(desk)
                errors.append(nil)
            } catch {
                errors.append(error as? ManualMachineError)
            }
        }
        XCTAssertEqual(errors, [
            nil, nil,
            .unavailable(TartManualMachineHost.WindowActivation.stillOpening.reason(for: "desk")),
            .unavailable(TartManualMachineHost.WindowActivation.withoutWindow.reason(for: "desk")),
            .refused(TartManualMachineHost.WindowActivation.declined.reason(for: "desk")),
            .unavailable(TartManualMachineHost.WindowActivation.notInThisSession.reason(for: "desk"))
        ])
        XCTAssertEqual(Set(script.pids).count, 1, "every request goes to the same, single tart run process")
        let stillRunning = await host.runningGuests().tart.filter { $0 == desk }
        XCTAssertEqual(stillRunning.count, 1, "no request starts a replacement")
    }

    /// `vm exec` at the process boundary: the stand-in's guest agent runs the command in no shell, with the input written
    /// to one pipe and both outputs drained from two more, so neither a flooding guest nor one that leaves its input
    /// unread can hold the app. The guest's commands are stubs on the agent's PATH.
    func testExecRunsACommandInAGuestThroughRealProcesses() async throws {
        let home = directory.appending(path: "home").path(percentEncoded: false)
        let host = TartManualMachineHost(shell: ProcessShell(), tartPath: directory.appending(path: "bin/tart").path(percentEncoded: false))
        let machines = ManualMachines(
            host: host, store: FileManualMachineStore(fileURL: directory.appending(path: "machines.json")), admission: CountingAdmission(),
            selectedLibrary: { home }, reservedNames: { [] }, startTimeout: .seconds(10), pollInterval: .milliseconds(50)
        )
        try await machines.createCopy(of: "base", named: "desk")
        let desk = ManualMachineID(library: home, name: "desk")
        let guest = directory.appending(path: "home/vms/desk")
        try installGuestCommands(in: guest)
        try await machines.start(desk)
        defer { try? Data("stopped".utf8).write(to: guest.appending(path: "state")) }
        let input = Data(repeating: 0x61, count: 300_000)
        func exec(_ arguments: [String], input: Data = Data(), timeout: Duration = .seconds(20)) async throws -> GuestCommandResult {
            try await machines.exec("desk", GuestCommand(arguments: arguments, timeout: timeout, standardInput: input))
        }

        let read = try await exec(["record"], input: input)
        XCTAssertEqual(read, GuestCommandResult(exitCode: 0, stdout: "read 300000 bytes\n"), "the whole input arrives, more than a pipe holds")
        XCTAssertEqual(try Data(contentsOf: guest.appending(path: "read")), input)
        let unread = try await exec(["record"])
        XCTAssertEqual(unread.stdout, "read 0 bytes\n", "with no input to pass on, the command reads none, as from /dev/null")
        let shown = try await exec(["show", "$GUEST", "a b", "*", ";", "`id`"])
        XCTAssertEqual(shown.stdout, "$GUEST\na b\n*\n;\n`id`\n", "the command runs in no shell: nothing in it is expanded or split")
        let both = try await exec(["speak"])
        XCTAssertEqual(both, GuestCommandResult(exitCode: 7, stdout: "out\n", stderr: "err\n"), "the command's own exit code and each output on its own")
        let left = try await exec(["leave"], input: input)
        XCTAssertEqual(left.exitCode, 0, "a command that leaves its input unread ends, and neither hangs the app nor signals it")
        let flooded = try await exec(["flood"])
        XCTAssertEqual(flooded, GuestCommandResult(exitCode: 0, stdout: flooded.stdout, stdoutTruncated: true), "the start is kept and the rest read and dropped")
        XCTAssertEqual(flooded.stdout.count, GuestCommand.outputLimit)
        XCTAssertTrue(flooded.stdout.allSatisfy { $0 == "x" })
        await refusal(of: { try await exec(["/nowhere/no-such-program"]) }, is: .guestAgent, "a program the agent cannot start answers 125 with no output")
        XCTAssertEqual(machines.machine(desk)?.state, .running, "a command neither starts nor stops the guest")
        try Data("192.168.64.21\n".utf8).write(to: guest.appending(path: "ip"))
        let address = try await host.ipAddress(of: desk)
        XCTAssertEqual(address, "192.168.64.21", "tart ip is read from the machine's own library")

        try Data().write(to: guest.appending(path: "agent-silent"))
        await refusal(of: { try await exec(["speak"]) }, is: .guestAgent)
        try FileManager.default.removeItem(at: guest.appending(path: "agent-silent"))
        try Data().write(to: guest.appending(path: "agent-away"))
        await refusal(of: { try await exec(["speak"]) }, is: .guestAgent)
        try FileManager.default.removeItem(at: guest.appending(path: "agent-away"))

        let began = ContinuousClock.now
        await refusal(of: { try await exec(["hang"], timeout: .milliseconds(400)) }, is: .timedOut)
        XCTAssertLessThan(began.duration(to: ContinuousClock.now), .seconds(5), "a hanging command is ended at its timeout, not waited out")
        let waited = Task { try await exec(["hang"], timeout: .seconds(60)) }
        try await Task.sleep(for: .milliseconds(300))
        waited.cancel()
        await refusal(of: { try await waited.value }, is: .timedOut, "a command nobody waits for any more is ended too")
        XCTAssertLessThan(began.duration(to: ContinuousClock.now), .seconds(10))
    }

    /// A guest that is not running is refused by name before Tart is asked, and by what Tart says when it stopped meanwhile.
    func testExecRefusesAGuestThatIsNotRunningByWhatTartSays() async throws {
        let home = directory.appending(path: "home").path(percentEncoded: false)
        let tartPath = directory.appending(path: "bin/tart").path(percentEncoded: false)
        let host = TartManualMachineHost(shell: ProcessShell(), tartPath: tartPath)
        let machines = ManualMachines(
            host: host, store: FileManualMachineStore(fileURL: directory.appending(path: "machines.json")), admission: CountingAdmission(),
            selectedLibrary: { home }, reservedNames: { [] }, startTimeout: .seconds(10), pollInterval: .milliseconds(50)
        )
        try await machines.createCopy(of: "base", named: "desk")
        let desk = ManualMachineID(library: home, name: "desk")
        await machines.refresh()
        let command = GuestCommand(arguments: ["/bin/echo"], timeout: .seconds(5))
        do {
            _ = try await machines.exec("desk", command)
            XCTFail("a stopped VM is refused")
        } catch {
            XCTAssertEqual(error as? GuestCommandError, GuestCommandError(.notRunning, "desk is stopped. Start it first; no command was run."))
        }
        await refusal(of: { try await host.exec(desk, command) }, is: .notRunning, "Tart asked anyway says the VM is not running")
        try FileManager.default.removeItem(at: directory.appending(path: "home/vms/desk"))
        await refusal(of: { try await host.exec(desk, command) }, is: .missing, "Tart no longer has the machine")
        let noTart = TartManualMachineHost(shell: ProcessShell(), tartPath: directory.appending(path: "nowhere/tart").path(percentEncoded: false))
        await refusal(of: { try await noTart.exec(desk, command) }, is: .tart, "Tart itself cannot be run")
    }

}

extension ManualMachineProcessTests {
    /// The copy keeps its archive, the unpacked item and the previous destination in scratch folders of their own, so a file or
    /// folder that happens to be named `payload.tar` or `previous` is copied like any other.
    func testItemsNamedLikeTheCopysOwnScratchFilesAreCopiedIntact() async throws {
        let home = directory.appending(path: "home").path(percentEncoded: false)
        let host = TartManualMachineHost(shell: ProcessShell(), tartPath: directory.appending(path: "bin/tart").path(percentEncoded: false))
        let machines = ManualMachines(
            host: host, store: FileManualMachineStore(fileURL: directory.appending(path: "machines.json")), admission: CountingAdmission(),
            selectedLibrary: { home }, reservedNames: { [] }, startTimeout: .seconds(10), pollInterval: .milliseconds(50)
        )
        try await machines.createCopy(of: "base", named: "desk")
        let desk = ManualMachineID(library: home, name: "desk")
        let guest = directory.appending(path: "home/vms/desk")
        try installGuestCommands(in: guest)
        try await machines.start(desk)
        defer { try? Data("stopped".utf8).write(to: guest.appending(path: "state")) }
        let guestDisk = directory.appending(path: "guest-disk")
        let hostFolder = directory.appending(path: "host-files")
        for folder in [guestDisk, hostFolder] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        func copy(_ direction: GuestCopyRequest.Direction, host hostPath: URL, guest guestPath: URL, overwrite: Bool) async throws {
            _ = try await host.copy(desk, GuestCopyRequest(
                direction: direction, hostPath: hostPath.path(percentEncoded: false),
                guestPath: guestPath.path(percentEncoded: false), overwrite: overwrite
            ))
        }
        func text(_ url: URL) throws -> String {
            try String(contentsOf: url, encoding: .utf8)
        }

        for name in ["payload.tar", "previous"] {
            let hostItem = hostFolder.appending(path: name)
            let guestItem = guestDisk.appending(path: name)
            try Data("host \(name)".utf8).write(to: hostItem)
            try await copy(.toGuest, host: hostItem, guest: guestItem, overwrite: false)
            XCTAssertEqual(try text(guestItem), "host \(name)", "\(name) arrives as it was sent")

            try Data("new host \(name)".utf8).write(to: hostItem)
            try await copy(.toGuest, host: hostItem, guest: guestItem, overwrite: true)
            XCTAssertEqual(try text(guestItem), "new host \(name)", "\(name) replaced by --overwrite is the new copy, not the old one")

            try Data("guest \(name)".utf8).write(to: guestItem)
            try await copy(.fromGuest, host: hostItem, guest: guestItem, overwrite: true)
            XCTAssertEqual(try text(hostItem), "guest \(name)", "\(name) comes back as it was")
            let leftovers = try FileManager.default.contentsOfDirectory(atPath: guestDisk.path(percentEncoded: false))
                .filter { !["payload.tar", "previous"].contains($0) }
            XCTAssertEqual(leftovers, [], "no scratch folder is left beside the destination")
        }

        let guestFolder = guestDisk.appending(path: "folder")
        try FileManager.default.createDirectory(at: guestFolder, withIntermediateDirectories: true)
        try Data("inner".utf8).write(to: guestFolder.appending(path: "payload.tar"))
        let hostCopy = hostFolder.appending(path: "folder")
        try await copy(.fromGuest, host: hostCopy, guest: guestFolder, overwrite: false)
        XCTAssertEqual(try text(hostCopy.appending(path: "payload.tar")), "inner", "a file named payload.tar inside a folder survives too")
    }

    /// A copy whose caller has left must stop the guest `tar` and leave an existing destination as it was.
    func testACancelledCopyStopsTheGuestTarAndLeavesTheDestination() async throws {
        let home = directory.appending(path: "home").path(percentEncoded: false)
        let host = TartManualMachineHost(shell: ProcessShell(), tartPath: directory.appending(path: "bin/tart").path(percentEncoded: false))
        let machines = ManualMachines(
            host: host, store: FileManualMachineStore(fileURL: directory.appending(path: "machines.json")), admission: CountingAdmission(),
            selectedLibrary: { home }, reservedNames: { [] }, startTimeout: .seconds(10), pollInterval: .milliseconds(50)
        )
        try await machines.createCopy(of: "base", named: "desk")
        let desk = ManualMachineID(library: home, name: "desk")
        let guest = directory.appending(path: "home/vms/desk")
        try installGuestCommands(in: guest)
        try await machines.start(desk)
        defer { try? Data("stopped".utf8).write(to: guest.appending(path: "state")) }
        let guestDisk = directory.appending(path: "guest-disk")
        let hostFolder = directory.appending(path: "host-files")
        for folder in [guestDisk, hostFolder] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        let guestFile = guestDisk.appending(path: "report.txt")
        let hostFile = hostFolder.appending(path: "report.txt")
        try Data("old guest content".utf8).write(to: guestFile)
        try Data("new host content".utf8).write(to: hostFile)
        try Data().write(to: guest.appending(path: "tar-hangs"))
        let hanging = guest.appending(path: "tar-hanging")
        defer {
            if let text = try? String(contentsOf: hanging, encoding: .utf8), let pid = Int32(text.trimmingCharacters(in: .whitespacesAndNewlines)) {
                kill(pid, SIGKILL)
            }
        }

        let began = ContinuousClock.now
        let copying = Task {
            try await host.copy(desk, GuestCopyRequest(
                direction: .toGuest, hostPath: hostFile.path(percentEncoded: false),
                guestPath: guestFile.path(percentEncoded: false), overwrite: true
            ))
        }
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while !FileManager.default.fileExists(atPath: hanging.path(percentEncoded: false)), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: hanging.path(percentEncoded: false)), "the guest tar started")
        copying.cancel()
        do {
            _ = try await copying.value
            XCTFail("a copy nobody waits for any more is ended")
        } catch is CancellationError {
        } catch {
            XCTFail("a cancelled copy reports that it was cancelled, not \(error)")
        }
        XCTAssertLessThan(began.duration(to: ContinuousClock.now), .seconds(8), "cancelling ends the guest tar instead of waiting it out")
        XCTAssertEqual(try String(contentsOf: guestFile, encoding: .utf8), "old guest content", "the destination stays as it was")
        XCTAssertEqual(
            try FileManager.default.contentsOfDirectory(atPath: guestDisk.path(percentEncoded: false)), ["report.txt"],
            "no scratch is left beside the destination"
        )
        if let text = try? String(contentsOf: hanging, encoding: .utf8), let pid = Int32(text.trimmingCharacters(in: .whitespacesAndNewlines)) {
            XCTAssertNotEqual(kill(pid, 0), 0, "the hanging guest tar is no longer running")
        }
    }

    /// Cancelling after the old guest destination has been moved aside must put that destination back.
    func testACancelledOverwritePutsBackTheDestinationMovedAside() async throws {
        let home = directory.appending(path: "home").path(percentEncoded: false)
        let host = TartManualMachineHost(shell: ProcessShell(), tartPath: directory.appending(path: "bin/tart").path(percentEncoded: false))
        let machines = ManualMachines(
            host: host, store: FileManualMachineStore(fileURL: directory.appending(path: "machines.json")), admission: CountingAdmission(),
            selectedLibrary: { home }, reservedNames: { [] }, startTimeout: .seconds(10), pollInterval: .milliseconds(50)
        )
        try await machines.createCopy(of: "base", named: "desk")
        let desk = ManualMachineID(library: home, name: "desk")
        let guest = directory.appending(path: "home/vms/desk")
        try installGuestCommands(in: guest)
        try await machines.start(desk)
        defer { try? Data("stopped".utf8).write(to: guest.appending(path: "state")) }
        let guestDisk = directory.appending(path: "guest-disk")
        let hostFolder = directory.appending(path: "host-files")
        for folder in [guestDisk, hostFolder] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        let guestFile = guestDisk.appending(path: "report.txt")
        let hostFile = hostFolder.appending(path: "report.txt")
        try Data("old guest content".utf8).write(to: guestFile)
        try Data("new host content".utf8).write(to: hostFile)
        try Data().write(to: guest.appending(path: "mv-hangs"))
        let hanging = guest.appending(path: "mv-hanging")
        defer {
            if let text = try? String(contentsOf: hanging, encoding: .utf8), let pid = Int32(text.trimmingCharacters(in: .whitespacesAndNewlines)) {
                kill(pid, SIGKILL)
            }
        }

        let began = ContinuousClock.now
        let copying = Task {
            try await host.copy(desk, GuestCopyRequest(
                direction: .toGuest, hostPath: hostFile.path(percentEncoded: false),
                guestPath: guestFile.path(percentEncoded: false), overwrite: true
            ))
        }
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while !FileManager.default.fileExists(atPath: hanging.path(percentEncoded: false)), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: hanging.path(percentEncoded: false)), "the guest mv finished and is waiting")
        XCTAssertFalse(FileManager.default.fileExists(atPath: guestFile.path(percentEncoded: false)), "the old destination has been moved aside")
        copying.cancel()
        do {
            _ = try await copying.value
            XCTFail("a copy nobody waits for any more is ended")
        } catch is CancellationError {
        } catch {
            XCTFail("a cancelled copy reports that it was cancelled, not \(error)")
        }
        XCTAssertLessThan(began.duration(to: ContinuousClock.now), .seconds(8), "cancelling ends the guest mv instead of waiting it out")
        XCTAssertEqual(try String(contentsOf: guestFile, encoding: .utf8), "old guest content", "the destination moved aside is put back")
        XCTAssertEqual(
            try FileManager.default.contentsOfDirectory(atPath: guestDisk.path(percentEncoded: false)), ["report.txt"],
            "no scratch is left beside the destination"
        )
    }

    /// Tart exits 1 when its guest agent cannot be reached, the same status `test -e` uses for a missing file.
    /// A restore that cannot ask the guest must keep the scratch folder that still holds the old destination.
    func testACancelledOverwriteKeepsScratchWhenTheGuestAgentCannotAnswerTheRestore() async throws {
        let home = directory.appending(path: "home").path(percentEncoded: false)
        let host = TartManualMachineHost(shell: ProcessShell(), tartPath: directory.appending(path: "bin/tart").path(percentEncoded: false))
        let machines = ManualMachines(
            host: host, store: FileManualMachineStore(fileURL: directory.appending(path: "machines.json")), admission: CountingAdmission(),
            selectedLibrary: { home }, reservedNames: { [] }, startTimeout: .seconds(10), pollInterval: .milliseconds(50)
        )
        try await machines.createCopy(of: "base", named: "desk")
        let desk = ManualMachineID(library: home, name: "desk")
        let guest = directory.appending(path: "home/vms/desk")
        try installGuestCommands(in: guest)
        try await machines.start(desk)
        defer { try? Data("stopped".utf8).write(to: guest.appending(path: "state")) }
        let guestDisk = directory.appending(path: "guest-disk")
        let hostFolder = directory.appending(path: "host-files")
        for folder in [guestDisk, hostFolder] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        let guestFile = guestDisk.appending(path: "report.txt")
        let hostFile = hostFolder.appending(path: "report.txt")
        try Data("old guest content".utf8).write(to: guestFile)
        try Data("new host content".utf8).write(to: hostFile)
        try Data().write(to: guest.appending(path: "mv-hangs"))
        let hanging = guest.appending(path: "mv-hanging")
        defer {
            if let text = try? String(contentsOf: hanging, encoding: .utf8), let pid = Int32(text.trimmingCharacters(in: .whitespacesAndNewlines)) {
                kill(pid, SIGKILL)
            }
        }

        let copying = Task {
            try await host.copy(desk, GuestCopyRequest(
                direction: .toGuest, hostPath: hostFile.path(percentEncoded: false),
                guestPath: guestFile.path(percentEncoded: false), overwrite: true
            ))
        }
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while !FileManager.default.fileExists(atPath: hanging.path(percentEncoded: false)), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: hanging.path(percentEncoded: false)), "the guest mv finished and is waiting")
        try Data().write(to: guest.appending(path: "agent-away"))
        copying.cancel()
        do {
            _ = try await copying.value
            XCTFail("a copy whose restore cannot ask the guest is not a finished copy")
        } catch let error as GuestCopyError {
            XCTAssertTrue(
                error.message.contains("could not be checked") || error.code == .guestAgent,
                "an unreachable agent is reported, not treated as a missing file: \(error)"
            )
        } catch is CancellationError {
            XCTFail("an unreachable agent must not look like a plain cancel that deleted the destination")
        } catch {
            XCTFail("an unreachable agent reports that the previous destination could not be checked, not \(error)")
        }
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: guestDisk.path(percentEncoded: false))
        let scratch = leftovers.first { $0.hasPrefix(".tartelet-copy-") }
        XCTAssertNotNil(scratch, "the scratch folder stays when the restore cannot ask the guest")
        if let scratch {
            let previous = guestDisk.appending(path: scratch).appending(path: "previous/report.txt")
            XCTAssertEqual(try String(contentsOf: previous, encoding: .utf8), "old guest content", "the old destination stays in scratch")
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: guestFile.path(percentEncoded: false)), "the destination was already moved aside")
    }

    /// A copy that never moved a destination aside must keep the error from the step that failed.
    func testAStoppedVMDuringACopyWithoutOverwriteKeepsTheNotRunningError() async throws {
        let home = directory.appending(path: "home").path(percentEncoded: false)
        let host = TartManualMachineHost(shell: ProcessShell(), tartPath: directory.appending(path: "bin/tart").path(percentEncoded: false))
        let machines = ManualMachines(
            host: host, store: FileManualMachineStore(fileURL: directory.appending(path: "machines.json")), admission: CountingAdmission(),
            selectedLibrary: { home }, reservedNames: { [] }, startTimeout: .seconds(10), pollInterval: .milliseconds(50)
        )
        try await machines.createCopy(of: "base", named: "desk")
        let desk = ManualMachineID(library: home, name: "desk")
        let guest = directory.appending(path: "home/vms/desk")
        try installGuestCommands(in: guest)
        try await machines.start(desk)
        defer { try? Data("stopped".utf8).write(to: guest.appending(path: "state")) }
        let guestDisk = directory.appending(path: "guest-disk")
        let hostFolder = directory.appending(path: "host-files")
        for folder in [guestDisk, hostFolder] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        let guestFile = guestDisk.appending(path: "fresh.txt")
        let hostFile = hostFolder.appending(path: "fresh.txt")
        try Data("new host content".utf8).write(to: hostFile)
        try Data().write(to: guest.appending(path: "stop-on-tar"))

        do {
            _ = try await host.copy(desk, GuestCopyRequest(
                direction: .toGuest, hostPath: hostFile.path(percentEncoded: false),
                guestPath: guestFile.path(percentEncoded: false), overwrite: false
            ))
            XCTFail("a copy whose VM stopped does not finish")
        } catch let error as GuestCopyError {
            XCTAssertEqual(error.code, .notRunning, "\(error)")
            XCTAssertFalse(
                error.message.contains("could not be checked"),
                "a copy that never moved a destination aside keeps its own error: \(error)"
            )
        } catch {
            XCTFail("a stopped VM reports that it stopped, not \(error)")
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: guestFile.path(percentEncoded: false)), "nothing was written to the new destination")
    }

    /// An overwrite that stops before the old destination is moved aside must keep `notRunning`.
    func testAStoppedVMDuringAnOverwriteBeforeTheMoveKeepsTheNotRunningError() async throws {
        let home = directory.appending(path: "home").path(percentEncoded: false)
        let host = TartManualMachineHost(shell: ProcessShell(), tartPath: directory.appending(path: "bin/tart").path(percentEncoded: false))
        let machines = ManualMachines(
            host: host, store: FileManualMachineStore(fileURL: directory.appending(path: "machines.json")), admission: CountingAdmission(),
            selectedLibrary: { home }, reservedNames: { [] }, startTimeout: .seconds(10), pollInterval: .milliseconds(50)
        )
        try await machines.createCopy(of: "base", named: "desk")
        let desk = ManualMachineID(library: home, name: "desk")
        let guest = directory.appending(path: "home/vms/desk")
        try installGuestCommands(in: guest)
        try await machines.start(desk)
        defer { try? Data("stopped".utf8).write(to: guest.appending(path: "state")) }
        let guestDisk = directory.appending(path: "guest-disk")
        let hostFolder = directory.appending(path: "host-files")
        for folder in [guestDisk, hostFolder] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        let guestFile = guestDisk.appending(path: "report.txt")
        let hostFile = hostFolder.appending(path: "report.txt")
        try Data("old guest content".utf8).write(to: guestFile)
        try Data("new host content".utf8).write(to: hostFile)
        try Data().write(to: guest.appending(path: "stop-on-tar"))

        do {
            _ = try await host.copy(desk, GuestCopyRequest(
                direction: .toGuest, hostPath: hostFile.path(percentEncoded: false),
                guestPath: guestFile.path(percentEncoded: false), overwrite: true
            ))
            XCTFail("a copy whose VM stopped does not finish")
        } catch let error as GuestCopyError {
            XCTAssertEqual(error.code, .notRunning, "\(error)")
            XCTAssertFalse(
                error.message.contains("could not be checked"),
                "an overwrite that never moved the destination aside keeps its own error: \(error)"
            )
        } catch {
            XCTFail("a stopped VM reports that it stopped, not \(error)")
        }
        XCTAssertEqual(try String(contentsOf: guestFile, encoding: .utf8), "old guest content", "the destination stays as it was")
    }

    /// `vm copy-file --overwrite` at the process boundary. The stand-in's guest runs the guest's real `tar`, `mv` and `rm`
    /// on a temporary folder that plays the guest's disk. A guest `tar` that fails, as when the VM stops or the disk fills,
    /// must leave a destination that already exists exactly as it was, in both directions.
    func testAFailedOverwriteCopyLeavesTheExistingDestinationInPlaceInBothDirections() async throws {
        let home = directory.appending(path: "home").path(percentEncoded: false)
        let host = TartManualMachineHost(shell: ProcessShell(), tartPath: directory.appending(path: "bin/tart").path(percentEncoded: false))
        let machines = ManualMachines(
            host: host, store: FileManualMachineStore(fileURL: directory.appending(path: "machines.json")), admission: CountingAdmission(),
            selectedLibrary: { home }, reservedNames: { [] }, startTimeout: .seconds(10), pollInterval: .milliseconds(50)
        )
        try await machines.createCopy(of: "base", named: "desk")
        let desk = ManualMachineID(library: home, name: "desk")
        let guest = directory.appending(path: "home/vms/desk")
        try installGuestCommands(in: guest)
        try await machines.start(desk)
        defer { try? Data("stopped".utf8).write(to: guest.appending(path: "state")) }
        let guestDisk = directory.appending(path: "guest-disk")
        let hostFolder = directory.appending(path: "host-files")
        for folder in [guestDisk, hostFolder] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        func text(_ url: URL) throws -> String {
            try String(contentsOf: url, encoding: .utf8)
        }
        func copy(_ direction: GuestCopyRequest.Direction, host hostPath: URL, guest guestPath: URL) async throws -> GuestCopyResult {
            try await host.copy(desk, GuestCopyRequest(
                direction: direction, hostPath: hostPath.path(percentEncoded: false),
                guestPath: guestPath.path(percentEncoded: false), overwrite: true
            ))
        }

        let guestFile = guestDisk.appending(path: "report.txt")
        let hostFile = hostFolder.appending(path: "report.txt")
        try Data("old guest content".utf8).write(to: guestFile)
        try Data("new host content".utf8).write(to: hostFile)
        try Data().write(to: guest.appending(path: "tar-fails"))
        do {
            _ = try await copy(.toGuest, host: hostFile, guest: guestFile)
            XCTFail("a guest tar that fails is a failed copy")
        } catch {
            XCTAssertEqual((error as? GuestCopyError)?.code, .copyFailed, "\(error)")
        }
        XCTAssertEqual(try text(guestFile), "old guest content", "the guest's file is still there after a failed copy")
        XCTAssertEqual(
            try FileManager.default.contentsOfDirectory(atPath: guestDisk.path(percentEncoded: false)), ["report.txt"],
            "no scratch is left beside it"
        )

        try Data("old host content".utf8).write(to: hostFile)
        try Data("new guest content".utf8).write(to: guestFile)
        do {
            _ = try await copy(.fromGuest, host: hostFile, guest: guestFile)
            XCTFail("a guest tar that fails is a failed copy")
        } catch {
            XCTAssertEqual((error as? GuestCopyError)?.code, .copyFailed, "\(error)")
        }
        XCTAssertEqual(try text(hostFile), "old host content", "the host's file is still there after a failed copy")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: hostFolder.path(percentEncoded: false)), ["report.txt"])

        try FileManager.default.removeItem(at: guest.appending(path: "tar-fails"))
        try Data("new host content".utf8).write(to: hostFile)
        _ = try await copy(.toGuest, host: hostFile, guest: guestFile)
        XCTAssertEqual(try text(guestFile), "new host content", "the same copy replaces the file once the guest's tar works")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: guestDisk.path(percentEncoded: false)), ["report.txt"])
        try Data("fresher guest content".utf8).write(to: guestFile)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: guestFile.path(percentEncoded: false))
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: hostFile.path(percentEncoded: false))
        _ = try await copy(.fromGuest, host: hostFile, guest: guestFile)
        XCTAssertEqual(try text(hostFile), "fresher guest content")
        XCTAssertEqual(
            try FileManager.default.attributesOfItem(atPath: hostFile.path(percentEncoded: false))[.posixPermissions] as? Int, 0o755,
            "the copy brings the guest file's permissions, as a copy to a new name would"
        )
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: hostFolder.path(percentEncoded: false)), ["report.txt"])

        let guestFolder = guestDisk.appending(path: "bundle")
        let hostBundle = hostFolder.appending(path: "bundle")
        try FileManager.default.createDirectory(at: guestFolder, withIntermediateDirectories: true)
        try Data("old".utf8).write(to: guestFolder.appending(path: "old.txt"))
        try FileManager.default.createDirectory(at: hostBundle, withIntermediateDirectories: true)
        try Data("new".utf8).write(to: hostBundle.appending(path: "new.txt"))
        _ = try await copy(.toGuest, host: hostBundle, guest: guestFolder)
        XCTAssertEqual(
            try FileManager.default.contentsOfDirectory(atPath: guestFolder.path(percentEncoded: false)), ["new.txt"],
            "a folder is replaced, not merged"
        )

        let hostSwap = hostFolder.appending(path: "swap")
        try Data("a file".utf8).write(to: hostSwap)
        let guestSwap = guestDisk.appending(path: "swap")
        try FileManager.default.createDirectory(at: guestSwap, withIntermediateDirectories: true)
        try Data("inner".utf8).write(to: guestSwap.appending(path: "inner.txt"))
        _ = try await copy(.fromGuest, host: hostSwap, guest: guestSwap)
        XCTAssertEqual(
            try FileManager.default.contentsOfDirectory(atPath: hostSwap.path(percentEncoded: false)), ["inner.txt"],
            "a folder from the guest replaces a file of the same name on the host"
        )
    }
}

private extension ManualMachineProcessTests {
    func installGuestCommands(in guest: URL) throws {
        try Data().write(to: guest.appending(path: "guest-exec"))
        let bin = guest.appending(path: "guest-bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let stubs = [
            "record": #"/bin/cat > "$GUEST/read"; printf 'read %s bytes\n' "$(/usr/bin/wc -c < "$GUEST/read" | /usr/bin/tr -d ' ')""#,
            "show": #"printf '%s\n' "$@""#,
            "speak": #"echo out; echo err >&2; exit 7"#,
            "leave": #"exit 0"#,
            "flood": #"/usr/bin/head -c 1200000 /dev/zero | /usr/bin/tr '\0' x"#,
            // exec, so the stub takes the stand-in's own process: ending that ends the wait, with nothing left behind.
            "hang": #"exec /bin/sleep 30"#
        ]
        for (name, body) in stubs {
            let url = bin.appending(path: name)
            try Data(("#!/bin/sh\n" + body + "\n").utf8).write(to: url)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path(percentEncoded: false))
        }
    }

    func refusal(
        of run: () async throws -> GuestCommandResult, is code: GuestCommandError.Code, _ what: String = "", line: UInt = #line
    ) async {
        do {
            let result = try await run()
            XCTFail("\(what): expected \(code), got exit \(result.exitCode) \(result.stderr)", line: line)
        } catch {
            XCTAssertEqual((error as? GuestCommandError)?.code, code, "\(what): \(error)", line: line)
        }
    }
}

private struct GuestExample {
    let flags: [String]
    let answer: TartManualMachineHost.ShutdownAnswer
    let calls: [String]
}

private extension ManualMachineProcessTests {
    func installGuestStubs(for name: String, flags: [String]) throws {
        let guest = directory.appending(path: "home/vms/\(name)")
        let bin = guest.appending(path: "guest-bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        for flag in ["polkit-denies", "sudo-denied", "inhibited"] {
            try? FileManager.default.removeItem(at: guest.appending(path: flag))
        }
        for flag in flags {
            try Data().write(to: guest.appending(path: flag))
        }
        for (stub, body) in [("systemctl", Self.systemctlStub), ("sudo", Self.sudoStub)] {
            let url = bin.appending(path: stub)
            try Data(body.utf8).write(to: url)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path(percentEncoded: false))
        }
    }

    // Shell builtins only: PATH holds nothing but these two stubs.
    static let systemctlStub = #"""
    #!/bin/sh
    printf '%s systemctl %s\n' "${PRIVILEGED:-user}" "$*" >> "$GUEST/calls"
    if [ -e "$GUEST/inhibited" ]; then
        echo 'Operation inhibited by "editor" (PID 7 "editor", user dev), reason is "Unsaved work".' >&2
        echo 'Please retry operation after closing inhibitors and logging out other users.' >&2
        exit 1
    fi
    if [ -z "$PRIVILEGED" ] && [ -e "$GUEST/polkit-denies" ]; then
        echo 'Call to PowerOff failed: Interactive authentication required.' >&2
        exit 1
    fi
    printf stopped > "$GUEST/state"
    """#

    static let sudoStub = #"""
    #!/bin/sh
    [ "$1" = -n ] || exit 98
    shift
    if [ -e "$GUEST/sudo-denied" ]; then
        printf 'sudo denied %s\n' "$*" >> "$GUEST/calls"
        echo 'sudo: a password is required' >&2
        exit 1
    fi
    PRIVILEGED=root exec "$@"
    """#

    static let source = #"""
// A stand-in for Tart used only by ManualMachineProcessTests. State lives under $TART_HOME/vms/<name>/:
// `state` holds running or stopped, `exit-now` makes `run` exit at once, `refuse-shutdown` makes a macOS `exec` fail,
// `guest-exec` makes `exec` run a command the way Tart's guest agent does, with the `guest-bin` stubs as its PATH.
// A Linux request (`exec <name> sh -c ...`) runs in /bin/sh with PATH set to the machine's `guest-bin` stubs only.
#include <dirent.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <unistd.h>

static char path[4096];

static const char *vm(const char *name, const char *file) {
    snprintf(path, sizeof path, "%s/vms/%s%s%s", getenv("TART_HOME"), name, file ? "/" : "", file ? file : "");
    return path;
}

static void write_state(const char *name, const char *state) {
    FILE *f = fopen(vm(name, "state"), "w");
    if (f) { fputs(state, f); fclose(f); }
}

static int is_running(const char *name) {
    char buffer[16] = {0};
    FILE *f = fopen(vm(name, "state"), "r");
    if (!f) return 0;
    fgets(buffer, sizeof buffer, f);
    fclose(f);
    return strcmp(buffer, "running") == 0;
}

int main(int argc, char **argv) {
    if (argc < 2) return 2;
    const char *command = argv[1];
    if (strcmp(command, "run") == 0 && argc > 2 && strcmp(argv[2], "--help") == 0) {
        puts("  --no-clipboard          Disable clipboard sharing between host and guest.");
        return 0;
    }
    if (strcmp(command, "run") == 0) {
        const char *name = argv[argc - 1];
        if (access(vm(name, "exit-now"), F_OK) == 0) return 3;
        int config = open(vm(name, "config.json"), O_RDONLY);
        write_state(name, "running");
        while (is_running(name)) usleep(50000);
        close(config);
        return 0;
    }
    if (strcmp(command, "exec") == 0 && argc > 3) {
        // What Tart says of a VM it cannot run a command in. A VM marked `guest-exec` then runs the command the way Tart's
        // guest agent does: no shell, the guest's `guest-bin` stubs as its PATH, and standard input only for `-i`.
        // `tar-fails` makes a guest `tar -xf` or `-cf` exit 1, as a stopped VM or a full disk would.
        // `tar-hangs` makes that same `tar` wait and writes its pid to `tar-hanging`.
        // `stop-on-tar` stops the VM when that `tar` is asked, as a VM that dies just before unpack.
        // `mv-hangs` lets the first guest `mv` finish, then waits and writes its pid to `mv-hanging`.
        // `agent-silent` and `agent-away` are an agent that cannot start the command and one that does not answer.
        static char guest[4096];
        int interactive = strcmp(argv[2], "-i") == 0;
        int a = interactive ? 3 : 2;
        const char *name = argv[a];
        if (access(vm(name, "config.json"), F_OK) != 0 && access(vm(name, "state"), F_OK) != 0) { fprintf(stderr, "the specified VM \"%s\" does not exist\n", name); return 2; }
        if (access(vm(name, "guest-exec"), F_OK) == 0) {
            if (access(vm(name, "agent-silent"), F_OK) == 0) return 125;
            if (access(vm(name, "agent-away"), F_OK) == 0) {
                fputs("Failed to connect to the VM using its control socket: code = -1, is the Tart Guest Agent running?\n", stderr);
                return 1;
            }
        }
        if (!is_running(name)) { fprintf(stderr, "VM \"%s\" is not running\n", name); return 2; }
        if (access(vm(name, "guest-exec"), F_OK) == 0) {
            if (!interactive) { int none = open("/dev/null", O_RDONLY); dup2(none, 0); close(none); }
            if (access(vm(name, "tar-fails"), F_OK) == 0) {
                for (int i = a + 1; i < argc; i++) {
                    if (strcmp(argv[i], "-xf") == 0 || strcmp(argv[i], "-cf") == 0) { fputs("tar: simulated failure\n", stderr); return 1; }
                }
            }
            if (access(vm(name, "stop-on-tar"), F_OK) == 0) {
                for (int i = a + 1; i < argc; i++) {
                    if (strcmp(argv[i], "-xf") == 0 || strcmp(argv[i], "-cf") == 0) {
                        write_state(name, "stopped");
                        fprintf(stderr, "VM \"%s\" is not running\n", name);
                        return 2;
                    }
                }
            }
            if (access(vm(name, "tar-hangs"), F_OK) == 0) {
                for (int i = a + 1; i < argc; i++) {
                    if (strcmp(argv[i], "-xf") == 0 || strcmp(argv[i], "-cf") == 0) {
                        FILE *hanging = fopen(vm(name, "tar-hanging"), "w");
                        if (hanging) { fprintf(hanging, "%d\n", getpid()); fclose(hanging); }
                        sleep(20);
                        return 1;
                    }
                }
            }
            if (access(vm(name, "mv-hangs"), F_OK) == 0 && strcmp(argv[a + 1], "/bin/mv") == 0
                && access(vm(name, "mv-hanging"), F_OK) != 0) {
                pid_t child = fork();
                if (child == 0) { execvp(argv[a + 1], argv + a + 1); _exit(125); }
                int status = 0;
                if (child > 0) waitpid(child, &status, 0);
                FILE *hanging = fopen(vm(name, "mv-hanging"), "w");
                if (hanging) { fprintf(hanging, "%d\n", getpid()); fclose(hanging); }
                sleep(20);
                return child > 0 && WIFEXITED(status) ? WEXITSTATUS(status) : 1;
            }
            snprintf(guest, sizeof guest, "%s", vm(name, NULL));
            setenv("GUEST", guest, 1);
            setenv("PATH", vm(name, "guest-bin"), 1);
            unsetenv("ENV");
            unsetenv("BASH_ENV");
            execvp(argv[a + 1], argv + a + 1);
            return 125;
        }
    }
    if (strcmp(command, "exec") == 0 && argc > 3 && strcmp(argv[3], "sh") == 0) {
        static char guest[4096];
        snprintf(guest, sizeof guest, "%s", vm(argv[2], NULL));
        setenv("GUEST", guest, 1);
        setenv("PATH", vm(argv[2], "guest-bin"), 1);
        unsetenv("ENV");
        unsetenv("BASH_ENV");
        execv("/bin/sh", argv + 3);
        return 127;
    }
    if (strcmp(command, "exec") == 0 && argc > 2) {
        if (access(vm(argv[2], "refuse-shutdown"), F_OK) == 0) return 1;
        write_state(argv[2], "stopped");
        return 0;
    }
    if (strcmp(command, "clone") == 0 && argc > 3) {
        mkdir(vm(argv[3], NULL), 0755);
        FILE *f = fopen(vm(argv[3], "config.json"), "w");
        if (f) { fputs("{}", f); fclose(f); }
        return 0;
    }
    if (strcmp(command, "get") == 0) {
        puts("{\"OS\":\"linux\",\"CPU\":2,\"Memory\":2048}");
        return 0;
    }
    if (strcmp(command, "ip") == 0 && argc > 2) {
        if (!is_running(argv[2])) { fprintf(stderr, "VM \"%s\" is not running\n", argv[2]); return 1; }
        FILE *f = fopen(vm(argv[2], "ip"), "r");
        if (!f) return 1;
        char address[128] = {0};
        if (!fgets(address, sizeof address, f)) { fclose(f); return 1; }
        fclose(f);
        fputs(address, stdout);
        return 0;
    }
    if (strcmp(command, "list") == 0) {
        DIR *dir = opendir(vm("", NULL));
        if (!dir) return 1;
        struct dirent *entry;
        int first = 1;
        printf("[");
        while ((entry = readdir(dir))) {
            if (entry->d_name[0] == '.') continue;
            printf("%s{\"Name\":\"%s\",\"State\":\"%s\"}", first ? "" : ",", entry->d_name, is_running(entry->d_name) ? "running" : "stopped");
            first = 0;
        }
        printf("]\n");
        closedir(dir);
        return 0;
    }
    return 2;
}
"""#
}

private final class ScriptedActivations: @unchecked Sendable {
    private let lock = NSLock()
    private var outcomes: [TartManualMachineHost.WindowActivation]
    private var stored: [Int32] = []

    init(_ outcomes: [TartManualMachineHost.WindowActivation]) {
        self.outcomes = outcomes
    }

    var pids: [Int32] { lock.withLock { stored } }

    func next(_ pid: Int32) -> TartManualMachineHost.WindowActivation {
        lock.withLock {
            stored.append(pid)
            return outcomes.removeFirst()
        }
    }
}

private final class Activations: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [Int32] = []
    var values: [Int32] { lock.withLock { stored } }
    func append(_ pid: Int32) { lock.withLock { stored.append(pid) } }
}

@MainActor
private final class CountingAdmission: ManualMachineAdmission {
    var held: [String] = []

    func admitNow(slot: String, template: String) async throws -> AdmissionClaim {
        held.append(slot)
        return AdmissionClaim(slot: slot)
    }

    func admitNow(slot: String, spec: GuestSpec) async throws -> AdmissionClaim {
        try await admitNow(slot: slot, template: slot)
    }

    func release(_ claim: AdmissionClaim) async {
        held.removeAll { $0 == claim.slot }
    }
}

private func waitUntil(timeout: Duration = .seconds(5), _ condition: () -> Bool) async throws {
    let deadline = ContinuousClock.now + timeout
    while !condition() {
        guard ContinuousClock.now < deadline else {
            throw ManualMachineError.unavailable("timed out")
        }
        try await Task.sleep(for: .milliseconds(20))
    }
}
