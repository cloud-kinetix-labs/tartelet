import Foundation
import VirtualMachineDomain

/// Copying a file or folder through `tart exec` and the guest's `tar`. Binary streams stay off the 1 MiB exec cap.
extension TartManualMachineHost {
    public func copy(_ id: ManualMachineID, _ request: GuestCopyRequest) async throws -> GuestCopyResult {
        do {
            switch request.direction {
            case .toGuest:
                return try await copyToGuest(id, request)
            case .fromGuest:
                return try await copyFromGuest(id, request)
            }
        } catch let error as GuestCopyError {
            throw error
        } catch GuestCopyProcessError.timedOut {
            throw GuestCopyError(.copyFailed, "The copy with \(id.name) did not finish in time. Look in the VM before trying again.")
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw GuestCopyError(.tart, "Tart could not copy a file with \(id.name): \(error.localizedDescription)")
        }
    }
}

private extension TartManualMachineHost {
    func copyToGuest(_ id: ManualMachineID, _ request: GuestCopyRequest) async throws -> GuestCopyResult {
        let host = request.hostPath
        let guest = request.guestPath
        let (parent, name) = try guestItem(guest)
        guard !host.isEmpty, host != "/" else {
            throw GuestCopyError(.copyFailed, "The host path \(host) is not a file or folder name Tartelet can copy.")
        }
        guard GuestCopyItems.exists(host) else {
            throw GuestCopyError(.missingSource, "No file or folder is at \(host). Nothing was copied.")
        }
        let bytes = try GuestCopyItems.bytes(at: host)
        try await refuseExistingGuest(id, path: guest, overwrite: request.overwrite)
        if !parent.isEmpty, parent != "/" {
            try await guestRun(id, ["/bin/mkdir", "-p", "--", parent])
        }
        let archive = try pack(host: host, as: name)
        defer { try? FileManager.default.removeItem(at: archive.directory) }
        let tar = try await guestTar(id)
        let directory = parent.isEmpty ? "." : parent
        let scratch = (directory as NSString).appendingPathComponent(".tartelet-copy-\(UUID().uuidString)")
        // The new item and the old destination each get a folder of their own, so neither can be named like the other.
        let unpackedFolder = (scratch as NSString).appendingPathComponent("new")
        let previous = ((scratch as NSString).appendingPathComponent("previous") as NSString).appendingPathComponent(name)
        var movedAside = false
        do {
            try await guestRun(id, ["/bin/mkdir", "--", scratch, unpackedFolder, (scratch as NSString).appendingPathComponent("previous")])
            let extracted = try await guestExec(id, [tar, "-C", unpackedFolder, "-xf", "-"], stdinFile: archive.tar)
            try throwIfGuestFailed(extracted, id: id, doing: "write \(guest)")
            try await placeOnGuest(
                id, from: (unpackedFolder as NSString).appendingPathComponent(name), to: guest,
                previous: previous, overwrite: request.overwrite, movedAside: &movedAside
            )
            try? await guestRun(id, ["/bin/rm", "-rf", "--", scratch], cancellable: false)
        } catch let kept as PreviousKept {
            throw kept.error
        } catch {
            if error is CancellationError || !(error is GuestCopyProcessError) {
                if movedAside {
                    do {
                        try await putBackMovedAside(id, guest: guest, previous: previous)
                    } catch let kept as PreviousKept {
                        throw kept.error
                    }
                }
                try? await guestRun(id, ["/bin/rm", "-rf", "--", scratch], cancellable: false)
            }
            throw error
        }
        return GuestCopyResult(destination: guest, bytesCopied: bytes)
    }

    /// The old destination is in the scratch folder and could not be put back, so that folder must stay.
    struct PreviousKept: Error {
        var error: GuestCopyError
    }

    /// Whatever was there before stays until the new copy has been unpacked, and goes back if the move into place fails
    /// or the copy is cancelled after the old destination has been moved aside. `movedAside` is set before that move, because
    /// the move can finish even when Tart then reports that the copy was cancelled. Tart refusing that move with `notRunning`,
    /// `missing` or `guestAgent` moved nothing, so the flag is cleared and that error is kept. After a restore the flag is
    /// cleared so the outer cleanup does not ask the guest a second time.
    func placeOnGuest(
        _ id: ManualMachineID, from unpacked: String, to guest: String, previous: String, overwrite: Bool,
        movedAside: inout Bool
    ) async throws {
        do {
            if overwrite, try await guestExists(id, guest) {
                movedAside = true
                do {
                    try await guestRun(id, ["/bin/mv", "--", guest, previous])
                } catch let error as GuestCopyError
                    where error.code == .notRunning || error.code == .missing || error.code == .guestAgent {
                    movedAside = false
                    throw error
                }
            }
            try await guestRun(id, ["/bin/mv", "--", unpacked, guest])
        } catch {
            if movedAside {
                try await putBackMovedAside(id, guest: guest, previous: previous)
                movedAside = false
            }
            throw error
        }
    }

    /// The move aside can finish even when its Tart process then reports that the copy was cancelled.
    func putBackMovedAside(_ id: ManualMachineID, guest: String, previous: String) async throws {
        let previousThere: Bool
        let guestThere: Bool
        do {
            previousThere = try await guestExists(id, previous, cancellable: false)
            guestThere = try await guestExists(id, guest, cancellable: false)
        } catch {
            throw PreviousKept(error: GuestCopyError(
                .copyFailed, "The copy to \(guest) in \(id.name) failed, and whether the previous \(guest) is still at \(previous) could not be checked."
            ))
        }
        guard previousThere, !guestThere else {
            return
        }
        do {
            try await guestRun(id, ["/bin/mv", "--", previous, guest], cancellable: false)
        } catch {
            throw PreviousKept(error: GuestCopyError(
                .copyFailed, "The copy to \(guest) in \(id.name) failed, and the previous \(guest) could not be put back. It is at \(previous)."
            ))
        }
    }

    func copyFromGuest(_ id: ManualMachineID, _ request: GuestCopyRequest) async throws -> GuestCopyResult {
        let host = request.hostPath
        let guest = request.guestPath
        let (parent, name) = try guestItem(guest)
        guard !host.isEmpty, host != "/" else {
            throw GuestCopyError(.copyFailed, "The host path \(host) is not a file or folder name Tartelet can write.")
        }
        guard try await guestExists(id, guest) else {
            throw GuestCopyError(.missingSource, "No file or folder is at \(guest) in \(id.name). Nothing was copied.")
        }
        if GuestCopyItems.exists(host) {
            guard request.overwrite else {
                throw GuestCopyError(
                    .destinationExists, "\(host) already exists. Pass --overwrite to replace it. Nothing was changed."
                )
            }
        }
        let scratch = FileManager.default.temporaryDirectory.appending(path: "tartelet-copy-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        // The archive and the unpacked item sit in different folders, so an item named like the archive cannot overwrite it.
        let archive = scratch.appending(path: "payload.tar")
        let unpackedFolder = scratch.appending(path: "unpacked")
        try FileManager.default.createDirectory(at: unpackedFolder, withIntermediateDirectories: true)
        let tar = try await guestTar(id)
        let packed = try await guestExec(
            id, [tar, "-C", parent.isEmpty ? "." : parent, "-cf", "-", "--", name], stdoutFile: archive
        )
        try throwIfGuestFailed(packed, id: id, doing: "read \(guest)")
        let extract = try await GuestCopyProcess.run(
            executable: "/usr/bin/tar", arguments: ["-C", unpackedFolder.path, "-xf", archive.path]
        )
        guard extract.exitCode == 0 else {
            throw GuestCopyError(.copyFailed, "The archive from \(id.name) could not be unpacked: \(extract.stderr)")
        }
        let unpacked = unpackedFolder.appending(path: name)
        let hostParent = (host as NSString).deletingLastPathComponent
        if !hostParent.isEmpty, hostParent != "/" {
            try FileManager.default.createDirectory(atPath: hostParent, withIntermediateDirectories: true)
        }
        if GuestCopyItems.exists(host) {
            _ = try FileManager.default.replaceItemAt(URL(fileURLWithPath: host), withItemAt: unpacked, options: .usingNewMetadataOnly)
        } else {
            try FileManager.default.moveItem(at: unpacked, to: URL(fileURLWithPath: host))
        }
        let bytes = try GuestCopyItems.bytes(at: host)
        return GuestCopyResult(destination: host, bytesCopied: bytes)
    }

    func refuseExistingGuest(_ id: ManualMachineID, path: String, overwrite: Bool) async throws {
        guard try await guestExists(id, path) else {
            return
        }
        guard overwrite else {
            throw GuestCopyError(
                .destinationExists, "\(path) already exists in \(id.name). Pass --overwrite to replace it. Nothing was changed."
            )
        }
    }

    func guestItem(_ path: String) throws -> (parent: String, name: String) {
        let name = (path as NSString).lastPathComponent
        guard !path.isEmpty, !name.isEmpty, name != "/", name != ".", name != ".." else {
            throw GuestCopyError(.copyFailed, "The guest path \(path) is not a file or folder name Tartelet can copy.")
        }
        return ((path as NSString).deletingLastPathComponent, name)
    }

    func guestExists(_ id: ManualMachineID, _ path: String, cancellable: Bool = true) async throws -> Bool {
        let probe = path.hasPrefix("-") ? "./\(path)" : path
        let result = try await guestExec(id, ["/bin/test", "-e", probe], cancellable: cancellable)
        if result.exitCode == 0 {
            return true
        }
        // `test -e` exits 1 with no message when the path is absent. Tart uses that same status when its guest agent
        // cannot be reached, and that failure carries Tart's message.
        if result.exitCode == 1, result.stderr.trimmingCharacters(in: .newlines).isEmpty {
            return false
        }
        try throwIfGuestFailed(result, id: id, doing: "look for \(path)")
        return false
    }

    func guestTar(_ id: ManualMachineID) async throws -> String {
        for candidate in ["/usr/bin/tar", "/bin/tar"] {
            let result = try await guestExec(id, ["/bin/test", "-x", candidate])
            if result.exitCode == 0 {
                return candidate
            }
        }
        throw GuestCopyError(.guestAgent, "\(id.name) has no tar Tartelet can run, so nothing was copied.")
    }

    func guestRun(_ id: ManualMachineID, _ arguments: [String], cancellable: Bool = true) async throws {
        let result = try await guestExec(id, arguments, cancellable: cancellable)
        try throwIfGuestFailed(result, id: id, doing: arguments.joined(separator: " "))
    }

    func guestExec(
        _ id: ManualMachineID, _ arguments: [String], stdinFile: URL? = nil, stdoutFile: URL? = nil, cancellable: Bool = true
    ) async throws -> GuestCopyProcess.Outcome {
        var tartArguments = ["exec"]
        if stdinFile != nil {
            tartArguments.append("-i")
        }
        tartArguments.append(id.name)
        tartArguments += arguments
        return try await GuestCopyProcess.run(
            executable: try locateTart(), arguments: tartArguments, environment: ["TART_HOME": id.library],
            stdinFile: stdinFile, stdoutFile: stdoutFile, cancellable: cancellable
        )
    }

    func throwIfGuestFailed(_ result: GuestCopyProcess.Outcome, id: ManualMachineID, doing: String) throws {
        guard result.exitCode != 0 else {
            return
        }
        let said = result.stderr.trimmingCharacters(in: .newlines)
        if said.contains("is the Tart Guest Agent running?") {
            throw GuestCopyError(.guestAgent, "\(id.name) runs, but its Tart guest agent did not answer, so nothing was copied: \(said)")
        }
        if said == "VM \"\(id.name)\" is not running" {
            throw GuestCopyError(.notRunning, "\(id.name) stopped before the copy could run, so nothing was copied.")
        }
        if said == "the specified VM \"\(id.name)\" does not exist" {
            throw GuestCopyError(.missing, "Tart no longer lists \(id.name) in its library, so nothing was copied.")
        }
        if result.exitCode == 125, said.isEmpty {
            throw GuestCopyError(
                .guestAgent, "The Tart guest agent of \(id.name) could not run a copy step, so nothing was copied."
            )
        }
        throw GuestCopyError(.copyFailed, "Could not \(doing) in \(id.name): \(said.isEmpty ? "exit \(result.exitCode)" : said)")
    }

    func pack(host: String, as name: String) throws -> (directory: URL, tar: URL) {
        let directory = FileManager.default.temporaryDirectory.appending(path: "tartelet-copy-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let stagedFolder = directory.appending(path: "staged")
        try FileManager.default.createDirectory(at: stagedFolder, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: URL(fileURLWithPath: host), to: stagedFolder.appending(path: name))
        let tar = directory.appending(path: "payload.tar")
        let packed = try runTar(["-C", stagedFolder.path, "-cf", tar.path, "--", name])
        guard packed == 0 else {
            throw GuestCopyError(.copyFailed, "The host file or folder \(host) could not be packed for the copy.")
        }
        return (directory, tar)
    }

    func runTar(_ arguments: [String]) throws -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        return process.terminationStatus
    }
}
