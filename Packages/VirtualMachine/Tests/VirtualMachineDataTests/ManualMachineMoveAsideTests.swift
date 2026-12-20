import ShellData
@testable import VirtualMachineData
@testable import VirtualMachineDomain
import XCTest

/// `vm copy-file --overwrite`: whatever Tart reports, the old guest destination is back, replaced, or in a scratch folder the error names.
extension ManualMachineProcessTests {
    /// A running `desk` whose guest runs commands the way Tart's guest agent does, and the host that copies to it.
    func runningCopyGuest(copyTimeout: Duration? = nil) async throws -> CopyGuest {
        let home = directory.appending(path: "home").path(percentEncoded: false)
        let host = TartManualMachineHost(
            shell: ProcessShell(), tartPath: directory.appending(path: "bin/tart").path(percentEncoded: false), copyTimeout: copyTimeout
        )
        let machines = ManualMachines(
            host: host, store: FileManualMachineStore(fileURL: directory.appending(path: "machines.json")), admission: CountingAdmission(),
            selectedLibrary: { home }, reservedNames: { [] }, startTimeout: .seconds(10), pollInterval: .milliseconds(50)
        )
        try await machines.createCopy(of: "base", named: "desk")
        let desk = ManualMachineID(library: home, name: "desk")
        let guest = directory.appending(path: "home/vms/desk")
        try installGuestCommands(in: guest)
        try await machines.start(desk)
        return CopyGuest(host: host, desk: desk, guest: guest)
    }

    /// Cancelling after the old guest destination has been moved aside must put that destination back.
    func testACancelledOverwritePutsBackTheDestinationMovedAside() async throws {
        let copyGuest = try await runningCopyGuest()
        let (host, desk, guest) = (copyGuest.host, copyGuest.desk, copyGuest.guest)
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
        let copyGuest = try await runningCopyGuest()
        let (host, desk, guest) = (copyGuest.host, copyGuest.desk, copyGuest.guest)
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
        var reported: GuestCopyError?
        do {
            _ = try await copying.value
            XCTFail("a copy whose restore cannot ask the guest is not a finished copy")
        } catch let error as GuestCopyError {
            reported = error
        } catch is CancellationError {
            XCTFail("an unreachable agent must not look like a plain cancel that deleted the destination")
        } catch {
            XCTFail("an unreachable agent reports where the previous destination is, not \(error)")
        }
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: guestDisk.path(percentEncoded: false))
        let scratch = leftovers.first { $0.hasPrefix(".tartelet-copy-") }
        XCTAssertNotNil(scratch, "the scratch folder stays when the restore cannot ask the guest")
        if let scratch {
            let previous = guestDisk.appending(path: scratch).appending(path: "previous/report.txt")
            XCTAssertEqual(try String(contentsOf: previous, encoding: .utf8), "old guest content", "the old destination stays in scratch")
            XCTAssertTrue(
                reported?.message.contains(previous.path(percentEncoded: false)) == true,
                "the error names where the old destination is: \(String(describing: reported))"
            )
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: guestFile.path(percentEncoded: false)), "the destination was already moved aside")
    }

    /// A copy that stops before a destination is moved aside, including at the move itself, must keep `notRunning`.
    func testAStoppedVMBeforeTheMoveKeepsTheNotRunningError() async throws {
        let copyGuest = try await runningCopyGuest()
        let (host, desk, guest) = (copyGuest.host, copyGuest.desk, copyGuest.guest)
        defer { try? Data("stopped".utf8).write(to: guest.appending(path: "state")) }
        let guestDisk = directory.appending(path: "guest-disk")
        let hostFolder = directory.appending(path: "host-files")
        for folder in [guestDisk, hostFolder] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        try Data().write(to: guest.appending(path: "stop-on-tar"))

        for overwrite in [false, true] {
            try Data("running".utf8).write(to: guest.appending(path: "state"))
            let name = overwrite ? "report.txt" : "fresh.txt"
            let guestFile = guestDisk.appending(path: name)
            let hostFile = hostFolder.appending(path: name)
            if overwrite { try Data("old guest content".utf8).write(to: guestFile) }
            try Data("new host content".utf8).write(to: hostFile)
            do {
                _ = try await host.copy(desk, GuestCopyRequest(
                    direction: .toGuest, hostPath: hostFile.path(percentEncoded: false),
                    guestPath: guestFile.path(percentEncoded: false), overwrite: overwrite
                ))
                XCTFail("a copy whose VM stopped does not finish")
            } catch let error as GuestCopyError {
                XCTAssertEqual(error.code, .notRunning, "overwrite \(overwrite): \(error)")
                XCTAssertFalse(error.message.contains("could not be checked"), "kept its own error: \(error)")
            } catch {
                XCTFail("a stopped VM reports that it stopped, not \(error)")
            }
            if overwrite {
                XCTAssertEqual(try String(contentsOf: guestFile, encoding: .utf8), "old guest content")
            } else {
                XCTAssertFalse(FileManager.default.fileExists(atPath: guestFile.path(percentEncoded: false)))
            }
        }

        try FileManager.default.removeItem(at: guest.appending(path: "stop-on-tar"))
        try Data().write(to: guest.appending(path: "stop-on-mv"))
        try Data("running".utf8).write(to: guest.appending(path: "state"))
        let aside = guestDisk.appending(path: "aside.txt")
        let hostAside = hostFolder.appending(path: "aside.txt")
        try Data("old guest content".utf8).write(to: aside)
        try Data("new host content".utf8).write(to: hostAside)
        do {
            _ = try await host.copy(desk, GuestCopyRequest(
                direction: .toGuest, hostPath: hostAside.path(percentEncoded: false),
                guestPath: aside.path(percentEncoded: false), overwrite: true
            ))
            XCTFail("a copy whose VM stopped does not finish")
        } catch let error as GuestCopyError {
            XCTAssertEqual(error.code, .notRunning, "\(error)")
            XCTAssertFalse(error.message.contains("could not be checked"), "kept its own error: \(error)")
        } catch {
            XCTFail("a stopped VM reports that it stopped, not \(error)")
        }
        XCTAssertEqual(try String(contentsOf: aside, encoding: .utf8), "old guest content")
    }

    /// Tart refusing the move-aside `mv` without running it must keep that refusal, including `missing` and `guestAgent`.
    func testATartRefusalAtTheMoveAsideKeepsItsOwnError() async throws {
        let copyGuest = try await runningCopyGuest()
        let (host, desk, guest) = (copyGuest.host, copyGuest.desk, copyGuest.guest)
        defer { try? Data("stopped".utf8).write(to: guest.appending(path: "state")) }
        let guestDisk = directory.appending(path: "guest-disk")
        let hostFolder = directory.appending(path: "host-files")
        for folder in [guestDisk, hostFolder] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }

        let cases: [(String, GuestCopyError.Code)] = [
            ("agent-away-on-mv", .guestAgent), ("agent-silent-on-mv", .guestAgent), ("missing-on-mv", .missing),
            ("odd-refusal-on-mv", .copyFailed)
        ]
        for (flag, code) in cases {
            let leftovers = ["agent-away", "agent-silent", "agent-away-on-mv", "agent-silent-on-mv", "missing-on-mv", "odd-refusal-on-mv", "mv-log"]
            for leftover in leftovers {
                try? FileManager.default.removeItem(at: guest.appending(path: leftover))
            }
            try Data("{}".utf8).write(to: guest.appending(path: "config.json"))
            try Data("running".utf8).write(to: guest.appending(path: "state"))
            try Data().write(to: guest.appending(path: flag))
            let name = "\(flag).txt"
            let guestFile = guestDisk.appending(path: name)
            let hostFile = hostFolder.appending(path: name)
            try Data("old guest content".utf8).write(to: guestFile)
            try Data("new host content".utf8).write(to: hostFile)
            do {
                _ = try await host.copy(desk, GuestCopyRequest(
                    direction: .toGuest, hostPath: hostFile.path(percentEncoded: false),
                    guestPath: guestFile.path(percentEncoded: false), overwrite: true
                ))
                XCTFail("a copy whose move aside was refused does not finish")
            } catch let error as GuestCopyError {
                XCTAssertEqual(error.code, code, "\(flag): \(error)")
                XCTAssertFalse(error.message.contains("could not be checked"), "kept its own error: \(error)")
                if flag == "odd-refusal-on-mv" {
                    XCTAssertTrue(error.message.contains("simulated Tart refusal"), "an error of any kind is kept: \(error)")
                }
            } catch {
                XCTFail("\(flag) reports \(code), not \(error)")
            }
            XCTAssertEqual(try String(contentsOf: guestFile, encoding: .utf8), "old guest content")
        }
    }

    /// A failed move into place restores once. If the VM stops after that restore, the copy keeps the move error.
    func testAFailedMoveIntoPlaceKeepsItsErrorWhenTheVMStopsAfterRestore() async throws {
        let copyGuest = try await runningCopyGuest()
        let (host, desk, guest) = (copyGuest.host, copyGuest.desk, copyGuest.guest)
        try Data().write(to: guest.appending(path: "fail-place-stop-after-restore"))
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
        do {
            _ = try await host.copy(desk, GuestCopyRequest(
                direction: .toGuest, hostPath: hostFile.path(percentEncoded: false),
                guestPath: guestFile.path(percentEncoded: false), overwrite: true
            ))
            XCTFail("a copy whose move into place failed does not finish")
        } catch let error as GuestCopyError {
            XCTAssertTrue(error.message.contains("simulated place failure"), "kept the move error: \(error)")
            XCTAssertFalse(error.message.contains("could not be checked"), "did not replace it with a restore check: \(error)")
        } catch {
            XCTFail("a failed move into place reports that move, not \(error)")
        }
        XCTAssertEqual(try String(contentsOf: guestFile, encoding: .utf8), "old guest content")
    }

    /// Tart can report a refusal for a move aside that ran in the guest. What the guest holds decides the outcome: the old
    /// destination goes back once when the agent answers again, and stays in a scratch folder the error names when it does not.
    func testARefusalReportedAfterTheMoveAsideRanNeverLosesTheDestination() async throws {
        let copyGuest = try await runningCopyGuest()
        let (host, desk, guest) = (copyGuest.host, copyGuest.desk, copyGuest.guest)
        defer { try? Data("stopped".utf8).write(to: guest.appending(path: "state")) }
        let hostFolder = directory.appending(path: "host-files")
        try FileManager.default.createDirectory(at: hostFolder, withIntermediateDirectories: true)

        let legs: [(knobs: [String], agentAnswers: Bool)] = [
            (["away-after-mv"], true), (["silent-after-mv"], true),
            (["away-after-mv", "then-away"], false), (["silent-after-mv", "then-away"], false)
        ]
        for (index, leg) in legs.enumerated() {
            let what = leg.knobs.joined(separator: "+")
            for knob in ["agent-away", "away-after-mv", "silent-after-mv", "then-away", "mv-log"] {
                try? FileManager.default.removeItem(at: guest.appending(path: knob))
            }
            for knob in leg.knobs {
                try Data().write(to: guest.appending(path: knob))
            }
            let guestDisk = directory.appending(path: "guest-disk-\(index)")
            try FileManager.default.createDirectory(at: guestDisk, withIntermediateDirectories: true)
            let guestFile = guestDisk.appending(path: "report.txt")
            let hostFile = hostFolder.appending(path: "report.txt")
            try Data("old guest content".utf8).write(to: guestFile)
            try Data("new host content".utf8).write(to: hostFile)
            var reported: GuestCopyError?
            do {
                _ = try await host.copy(desk, GuestCopyRequest(
                    direction: .toGuest, hostPath: hostFile.path(percentEncoded: false),
                    guestPath: guestFile.path(percentEncoded: false), overwrite: true
                ))
                XCTFail("\(what): a copy whose move aside Tart reported as refused does not finish")
            } catch let error as GuestCopyError {
                reported = error
                XCTAssertEqual(error.code, .guestAgent, "\(what): the step's own error is kept: \(error)")
            } catch {
                XCTFail("\(what): reports the agent, not \(error)")
            }
            let restores = try String(contentsOf: guest.appending(path: "mv-log"), encoding: .utf8)
                .split(separator: "\n")
                .filter { $0.contains("/previous/") && $0.hasSuffix(" " + guestFile.path(percentEncoded: false)) }
            let listing = try FileManager.default.contentsOfDirectory(atPath: guestDisk.path(percentEncoded: false))
            if leg.agentAnswers {
                XCTAssertEqual(try String(contentsOf: guestFile, encoding: .utf8), "old guest content", "\(what): the old destination is back")
                XCTAssertEqual(listing, ["report.txt"], "\(what): no scratch is left beside the destination")
                XCTAssertEqual(restores.count, 1, "\(what): putting it back is asked for once")
            } else {
                XCTAssertFalse(FileManager.default.fileExists(atPath: guestFile.path(percentEncoded: false)), "\(what): it was moved aside")
                let scratch = listing.first { $0.hasPrefix(".tartelet-copy-") }
                XCTAssertNotNil(scratch, "\(what): the scratch folder stays when the guest cannot be asked")
                if let scratch {
                    let previous = guestDisk.appending(path: scratch).appending(path: "previous/report.txt")
                    XCTAssertEqual(try String(contentsOf: previous, encoding: .utf8), "old guest content", "\(what): kept in scratch")
                    XCTAssertTrue(
                        reported?.message.contains(previous.path(percentEncoded: false)) == true,
                        "\(what): the error names where the old destination is: \(String(describing: reported))"
                    )
                }
            }
        }
    }

    /// Tart can report a cancel or a refusal for a move into place that ran. The guest then holds the new item and no old
    /// one, so the copy reports the finished copy, not the failure Tart reported, and leaves no scratch.
    func testACancelOrRefusalAfterTheMoveIntoPlaceRanReportsTheFinishedCopy() async throws {
        let copyGuest = try await runningCopyGuest()
        let (host, desk, guest) = (copyGuest.host, copyGuest.desk, copyGuest.guest)
        defer { try? Data("stopped".utf8).write(to: guest.appending(path: "state")) }
        let hostFolder = directory.appending(path: "host-files")
        try FileManager.default.createDirectory(at: hostFolder, withIntermediateDirectories: true)
        let hanging = guest.appending(path: "mv-hanging")
        defer {
            if let text = try? String(contentsOf: hanging, encoding: .utf8), let pid = Int32(text.trimmingCharacters(in: .whitespacesAndNewlines)) {
                kill(pid, SIGKILL)
            }
        }
        for knob in ["away-after-place", "hang-after-place"] {
            for leftover in ["away-after-place", "hang-after-place", "mv-log", "mv-hanging"] {
                try? FileManager.default.removeItem(at: guest.appending(path: leftover))
            }
            try Data().write(to: guest.appending(path: knob))
            let guestDisk = directory.appending(path: "guest-disk-\(knob)")
            try FileManager.default.createDirectory(at: guestDisk, withIntermediateDirectories: true)
            let guestFile = guestDisk.appending(path: "report.txt")
            let hostFile = hostFolder.appending(path: "report.txt")
            try Data("old guest content".utf8).write(to: guestFile)
            try Data("new host content".utf8).write(to: hostFile)
            let copying = Task {
                try await host.copy(desk, GuestCopyRequest(
                    direction: .toGuest, hostPath: hostFile.path(percentEncoded: false),
                    guestPath: guestFile.path(percentEncoded: false), overwrite: true
                ))
            }
            if knob == "hang-after-place" {
                try await waitUntil { FileManager.default.fileExists(atPath: hanging.path(percentEncoded: false)) }
                copying.cancel()
            }
            do {
                let result = try await copying.value
                XCTAssertEqual(result.destination, guestFile.path(percentEncoded: false), knob)
                XCTAssertEqual(result.bytesCopied, 16, knob)
            } catch {
                XCTFail("\(knob): the guest holds the new item, so the copy is not reported as \(error)")
            }
            XCTAssertEqual(try String(contentsOf: guestFile, encoding: .utf8), "new host content", "\(knob): the new item is in place")
            XCTAssertEqual(
                try FileManager.default.contentsOfDirectory(atPath: guestDisk.path(percentEncoded: false)), ["report.txt"],
                "\(knob): no scratch is left beside the destination"
            )
        }
    }

    /// A step that timed out may still be running in the guest, so the copy does not ask the guest and keeps scratch.
    func testATimedOutMoveAsideKeepsScratchWithoutAskingTheGuest() async throws {
        let copyGuest = try await runningCopyGuest(copyTimeout: .seconds(2))
        let (host, desk, guest) = (copyGuest.host, copyGuest.desk, copyGuest.guest)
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
        var reported: GuestCopyError?
        do {
            _ = try await host.copy(desk, GuestCopyRequest(
                direction: .toGuest, hostPath: hostFile.path(percentEncoded: false),
                guestPath: guestFile.path(percentEncoded: false), overwrite: true
            ))
            XCTFail("a copy whose move aside timed out does not finish")
        } catch let error as GuestCopyError {
            reported = error
            XCTAssertEqual(error.code, .copyFailed, "\(error)")
            XCTAssertTrue(error.message.contains("did not finish in time"), "\(error)")
        } catch {
            XCTFail("a timed-out step reports that, not \(error)")
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: guestFile.path(percentEncoded: false)), "the guest was not asked to restore")
        let scratch = try FileManager.default.contentsOfDirectory(atPath: guestDisk.path(percentEncoded: false))
            .first { $0.hasPrefix(".tartelet-copy-") }
        XCTAssertNotNil(scratch, "the scratch folder stays")
        if let scratch {
            let previous = guestDisk.appending(path: scratch).appending(path: "previous/report.txt")
            XCTAssertEqual(try String(contentsOf: previous, encoding: .utf8), "old guest content", "the old destination is not deleted")
            XCTAssertTrue(
                reported?.message.contains(previous.path(percentEncoded: false)) == true,
                "the error names where the old destination is: \(String(describing: reported))"
            )
        }
    }

    /// A cancelled move aside can still land in the guest after the copy has looked. Cleanup must not delete it.
    func testAMoveAsideThatLandsAfterTheCancelIsKeptAndNamed() async throws {
        let copyGuest = try await runningCopyGuest()
        let (host, desk, guest) = (copyGuest.host, copyGuest.desk, copyGuest.guest)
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
        try Data().write(to: guest.appending(path: "mv-lands-late"))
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
        XCTAssertTrue(FileManager.default.fileExists(atPath: hanging.path(percentEncoded: false)), "the move aside was asked for")
        copying.cancel()
        var reported: GuestCopyError?
        do {
            _ = try await copying.value
            XCTFail("a cancelled copy does not finish")
        } catch let error as GuestCopyError {
            reported = error
        } catch {
            XCTFail("a move aside that landed after the cancel is reported with where it is, not \(error)")
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: guestFile.path(percentEncoded: false)), "the late move took the destination")
        let scratch = try FileManager.default.contentsOfDirectory(atPath: guestDisk.path(percentEncoded: false))
            .first { $0.hasPrefix(".tartelet-copy-") }
        XCTAssertNotNil(scratch, "the scratch folder holding the old destination stays")
        if let scratch {
            let previous = guestDisk.appending(path: scratch).appending(path: "previous/report.txt")
            XCTAssertEqual(try String(contentsOf: previous, encoding: .utf8), "old guest content", "the old destination is not deleted")
            XCTAssertTrue(
                reported?.message.contains(previous.path(percentEncoded: false)) == true,
                "the error names where the old destination is: \(String(describing: reported))"
            )
        }
    }
}

struct CopyGuest {
    let host: TartManualMachineHost
    let desk: ManualMachineID
    let guest: URL
}
