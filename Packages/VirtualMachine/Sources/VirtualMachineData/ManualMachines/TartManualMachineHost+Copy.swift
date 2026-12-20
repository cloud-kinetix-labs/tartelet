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
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw copyError(error, id)
        }
    }
}

private extension TartManualMachineHost {
    func copyError(_ error: Error, _ id: ManualMachineID) -> GuestCopyError {
        if let error = error as? GuestCopyError {
            return error
        }
        if case GuestCopyProcessError.timedOut? = error as? GuestCopyProcessError {
            return GuestCopyError(.copyFailed, "The copy with \(id.name) did not finish in time. Look in the VM before trying again.")
        }
        if error is CancellationError {
            return GuestCopyError(.copyFailed, "The copy with \(id.name) was cancelled before it finished.")
        }
        return GuestCopyError(.tart, "Tart could not copy a file with \(id.name): \(error.localizedDescription)")
    }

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
        let scratch = Scratch(
            folder: (directory as NSString).appendingPathComponent(".tartelet-copy-\(UUID().uuidString)"), name: name, guest: guest
        )
        var movingAside = false
        do {
            try await guestRun(id, ["/bin/mkdir", "--", scratch.folder, scratch.new, scratch.previousFolder])
            let extracted = try await guestExec(id, [tar, "-C", scratch.new, "-xf", "-"], stdinFile: archive.tar)
            try throwIfGuestFailed(extracted, id: id, doing: "write \(guest)")
            if request.overwrite, try await guestExists(id, guest) {
                // Set before the move: Tart can report a cancel or a refusal for a move that ran in the guest anyway.
                movingAside = true
                try await guestRun(id, ["/bin/mv", "--", guest, scratch.previous])
            }
            try await guestRun(id, ["/bin/mv", "--", scratch.newItem, guest])
        } catch {
            if movingAside {
                switch await settleMoveAside(id, after: error, scratch: scratch) {
                case .replaced:
                    return GuestCopyResult(destination: guest, bytesCopied: bytes)
                case .failed(let failure):
                    throw failure
                }
            }
            if !(error is GuestCopyProcessError) {
                try? await guestRun(id, ["/bin/rm", "-rf", "--", scratch.folder], cancellable: false)
            }
            throw error
        }
        try? await guestRun(id, ["/bin/rm", "-rf", "--", scratch.folder], cancellable: false)
        return GuestCopyResult(destination: guest, bytesCopied: bytes)
    }

    /// The copy's folder beside the destination. The new item and the old destination each get a folder of their own,
    /// so neither can be named like the other.
    struct Scratch {
        var folder: String
        var name: String
        var guest: String

        var new: String { (folder as NSString).appendingPathComponent("new") }
        var newItem: String { (new as NSString).appendingPathComponent(name) }
        var previousFolder: String { (folder as NSString).appendingPathComponent("previous") }
        var previous: String { (previousFolder as NSString).appendingPathComponent(name) }
    }

    enum Settled {
        /// The new item is in place and the old destination is gone, whatever Tart reported for the step that ran last.
        case replaced
        case failed(Error)
    }

    /// Once the move aside has been asked for, what the guest holds decides what happens, never which error Tart reported.
    /// The old destination goes back once if it is in scratch and nothing took its place. If the new item has gone into
    /// place, the copy finished: the old destination was replaced, scratch goes, and the copy succeeds, because reporting
    /// the failure Tart gave would say nothing was copied about a destination that now holds the new item. Otherwise
    /// cleanup can only remove an empty `previous` folder, so a move aside the guest finishes late is never deleted.
    /// Whenever the old destination may still be in scratch, the scratch stays and the error of the step that failed also
    /// says where to find it.
    func settleMoveAside(_ id: ManualMachineID, after failure: Error, scratch: Scratch) async -> Settled {
        let kept = Settled.failed(keptError(failure, id, scratch))
        // A step that timed out may still be running in the guest, and Tart that cannot start cannot ask it either.
        guard !(failure is GuestCopyProcessError) else {
            return kept
        }
        do {
            let previousThere = try await guestExists(id, scratch.previous, cancellable: false)
            let guestThere = try await guestExists(id, scratch.guest, cancellable: false)
            if previousThere, !guestThere {
                try await guestRun(id, ["/bin/mv", "--", scratch.previous, scratch.guest], cancellable: false)
            } else if previousThere, try await !guestExists(id, scratch.newItem, cancellable: false) {
                try? await guestRun(id, ["/bin/rm", "-rf", "--", scratch.folder], cancellable: false)
                return .replaced
            }
            try await guestRun(id, ["/bin/rm", "-rf", "--", scratch.new], cancellable: false)
            try await guestRun(id, ["/bin/rmdir", "--", scratch.previousFolder, scratch.folder], cancellable: false)
        } catch {
            return kept
        }
        return .failed(failure)
    }

    func keptError(_ failure: Error, _ id: ManualMachineID, _ scratch: Scratch) -> GuestCopyError {
        let error = copyError(failure, id)
        return GuestCopyError(
            error.code,
            "\(error.message) If \(scratch.guest) is missing from \(id.name), its previous version is at \(scratch.previous)."
        )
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
            stdinFile: stdinFile, stdoutFile: stdoutFile, cancellable: cancellable, timeout: copyTimeout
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
