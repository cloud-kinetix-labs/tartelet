import ControlProtocol
import Foundation
import SettingsDomain
import VirtualMachineDomain

/// `tartelet ssh-config`: maps each manual and role VM name to its current address and guest username.
/// Passwords are never read into the configuration and never written.
@MainActor
struct SSHConfigCommands {
    let manualMachines: ManualMachines
    let sshCredentialsStores: [RunnerPool: VirtualMachineSSHCredentialsStore]
    let files: SSHConfigFiles
    let app: ControlAppInfo

    func handle(_ invocation: ControlInvocation) async -> Data {
        let printOnly = invocation.switches.contains("--print")
        let install = invocation.switches.contains("--install")
        let uninstall = invocation.switches.contains("--uninstall")
        let modes = [printOnly, install, uninstall].filter(\.self).count
        if modes > 1 {
            return ControlJSON.failure(
                .usage, code: "usage",
                message: "ssh-config takes only one of --print, --install and --uninstall. Usage: tartelet \(invocation.command.usage)",
                app: app
            )
        }
        do {
            try Task.checkCancellation()
            if printOnly {
                let snapshot = try await snapshot()
                return reply(projection(snapshot, written: false, printed: true))
            }
            if uninstall {
                let snapshot = try await snapshot()
                let removed = try uninstallInclude()
                return reply(projection(snapshot, written: false, printed: false, uninstall: removed))
            }
            let snapshot = try await snapshot()
            try writeGenerated(snapshot.config)
            if install {
                let installed = try installInclude()
                return reply(projection(snapshot, written: true, printed: false, install: installed))
            }
            return reply(projection(snapshot, written: true, printed: false))
        } catch is CancellationError {
            return ControlJSON.failure(
                .refused, code: "cancelled",
                message: "The command stopped waiting before this ran, so nothing was changed.",
                app: app
            )
        } catch let error as SSHConfigStoreError {
            return ControlJSON.failure(.internalError, code: "storeFailed", message: error.message, app: app)
        } catch let error as GuestAccessError where error.code == .tart {
            return ControlJSON.failure(.refused, code: "tart", message: error.message, app: app)
        } catch {
            return ControlJSON.failure(.internalError, code: "internal", message: error.localizedDescription, app: app)
        }
    }

    /// Rewrites Tartelet's file when it already exists, so a changed address or a stopped VM is kept current.
    /// Discovery is left alone: this only re-reads machines already on the list.
    func refreshIfWritten() async {
        guard FileManager.default.fileExists(atPath: files.generated.path(percentEncoded: false)) else {
            return
        }
        do {
            let snapshot = try await snapshot()
            try writeGenerated(snapshot.config)
        } catch {
            return
        }
    }
}

private extension SSHConfigCommands {
    struct Snapshot {
        var config: String
        var hosts: [SSHConfigHost]
    }

    struct InstallResult {
        var userConfig: String
        var backup: String
        var include: String
        var installed: Bool
    }

    struct UninstallResult {
        var userConfig: String
        var uninstalled: Bool
    }

    func snapshot() async throws -> Snapshot {
        try Task.checkCancellation()
        await manualMachines.refreshListed(savingGone: false)
        try Task.checkCancellation()
        if let problem = manualMachines.storeProblem {
            throw GuestAccessError(.tart, problem)
        }
        var hosts: [SSHConfigHost] = []
        var lines = [
            "# Tartelet SSH configuration. Secrets are never written.",
            "# A stopped VM is marked with a comment and has no Host block."
        ]
        let machines = manualMachines.machines.sorted { $0.id.name < $1.id.name }
        var seen: Set<String> = []
        for machine in machines {
            let name = machine.id.name
            if seen.contains(name) {
                lines.append("# \(name) is listed more than once, so it has no Host block")
                hosts.append(SSHConfigHost(name: name, state: "ambiguous", address: nil, user: nil))
                continue
            }
            seen.insert(name)
            let state = ManualMachinesProjection.state(machine.state).0
            if machine.state != .running {
                lines.append("# \(name) is \(state)")
                hosts.append(SSHConfigHost(name: name, state: state, address: nil, user: nil))
                continue
            }
            do {
                let target = try await manualMachines.readGuestSSHTarget(of: name)
                guard Self.isSSHToken(name), Self.isSSHToken(target.address) else {
                    lines.append("# \(name) cannot be written as an SSH Host")
                    hosts.append(SSHConfigHost(name: name, state: state, address: nil, user: nil))
                    continue
                }
                let user = username(for: target.os).flatMap { Self.isSSHToken($0) ? $0 : nil }
                lines.append("Host \(name)")
                lines.append("  HostName \(target.address)")
                if let user {
                    lines.append("  User \(user)")
                }
                hosts.append(SSHConfigHost(name: name, state: state, address: target.address, user: user))
            } catch let error as GuestAccessError {
                let mark = error.code == .noAddress ? "running but has no address yet" : state
                lines.append("# \(name) is \(mark)")
                hosts.append(SSHConfigHost(name: name, state: state, address: nil, user: nil))
            }
        }
        let config = lines.joined(separator: "\n") + "\n"
        return Snapshot(config: config, hosts: hosts)
    }

    func username(for os: GuestOS) -> String? {
        let pool: RunnerPool = os == .linux ? .linux : .macOS
        let name = sshCredentialsStores[pool]?.username?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return name.isEmpty ? nil : name
    }

    static func isSSHToken(_ value: String) -> Bool {
        !value.isEmpty && value.unicodeScalars.allSatisfy { !$0.properties.isWhitespace && $0 != "\n" && $0 != "\r" }
    }

    func writeGenerated(_ config: String) throws {
        try write(config, to: files.generated, permissions: 0o600)
    }

    func installInclude() throws -> InstallResult {
        let include = files.includeLine
        let userPath = files.userConfig.path(percentEncoded: false)
        let existing = FileManager.default.fileExists(atPath: userPath) ? try read(files.userConfig) : ""
        if existing.split(separator: "\n", omittingEmptySubsequences: false).contains(where: { $0 == include }) {
            return InstallResult(
                userConfig: userPath, backup: files.backup.path(percentEncoded: false), include: include, installed: true
            )
        }
        try write(existing, to: files.backup, permissions: 0o600)
        let updated = existing.isEmpty ? include + "\n" : include + "\n" + existing
        let mode = existingMode(of: files.userConfig) ?? 0o600
        try write(updated, to: files.userConfig, permissions: mode)
        return InstallResult(
            userConfig: userPath, backup: files.backup.path(percentEncoded: false), include: include, installed: true
        )
    }

    func uninstallInclude() throws -> UninstallResult {
        let include = files.includeLine
        let userPath = files.userConfig.path(percentEncoded: false)
        guard FileManager.default.fileExists(atPath: userPath) else {
            return UninstallResult(userConfig: userPath, uninstalled: true)
        }
        let existing = try read(files.userConfig)
        let lines = existing.split(separator: "\n", omittingEmptySubsequences: false)
        guard lines.contains(where: { $0 == include }) else {
            return UninstallResult(userConfig: userPath, uninstalled: true)
        }
        let kept = lines.filter { $0 != include }
        var updated = kept.joined(separator: "\n")
        if existing.hasSuffix("\n"), !updated.hasSuffix("\n"), !updated.isEmpty {
            updated += "\n"
        }
        if kept.allSatisfy(\.isEmpty) {
            let backup = (try? read(files.backup)) ?? ""
            if backup.isEmpty, !Self.isSymbolicLink(files.userConfig) {
                try FileManager.default.removeItem(at: files.userConfig)
                return UninstallResult(userConfig: userPath, uninstalled: true)
            }
            updated = ""
        }
        let mode = existingMode(of: files.userConfig) ?? 0o600
        try write(updated, to: files.userConfig, permissions: mode)
        return UninstallResult(userConfig: userPath, uninstalled: true)
    }

    func projection(
        _ snapshot: Snapshot, written: Bool, printed: Bool, install: InstallResult? = nil, uninstall: UninstallResult? = nil
    ) -> SSHConfigProjection {
        SSHConfigProjection(
            path: files.generated.path(percentEncoded: false),
            config: snapshot.config,
            written: written,
            printed: printed,
            hosts: snapshot.hosts,
            installed: install != nil,
            uninstalled: uninstall != nil,
            userConfig: install?.userConfig ?? uninstall?.userConfig,
            backup: install?.backup,
            include: install?.include
        )
    }

    func reply(_ result: some Encodable) -> Data {
        ControlJSON.line(ControlReply(app: app, result: result))
    }

    func read(_ url: URL) throws -> String {
        do {
            return try String(contentsOf: url, encoding: .utf8)
        } catch {
            throw SSHConfigStoreError("The SSH configuration at \(url.path(percentEncoded: false)) could not be read.")
        }
    }

    /// An atomic write renames a new file over its path, which would turn a symbolic link into a plain file, so the write
    /// goes to the file the link points at and the link stays.
    func write(_ text: String, to url: URL, permissions: Int) throws {
        let target = Self.resolvingLinks(url)
        let folder = target.deletingLastPathComponent()
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try text.write(to: target, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: permissions], ofItemAtPath: target.path(percentEncoded: false))
        } catch {
            throw SSHConfigStoreError("The SSH configuration at \(url.path(percentEncoded: false)) could not be written.")
        }
    }

    static func isSymbolicLink(_ url: URL) -> Bool {
        (try? FileManager.default.destinationOfSymbolicLink(atPath: url.path(percentEncoded: false))) != nil
    }

    static func resolvingLinks(_ url: URL) -> URL {
        var current = url
        for _ in 0 ..< 16 where isSymbolicLink(current) {
            let destination = (try? FileManager.default.destinationOfSymbolicLink(atPath: current.path(percentEncoded: false))) ?? ""
            current = URL(fileURLWithPath: destination, relativeTo: current.deletingLastPathComponent()).standardizedFileURL
        }
        return current
    }

    func existingMode(of url: URL) -> Int? {
        let path = Self.resolvingLinks(url).path(percentEncoded: false)
        guard FileManager.default.fileExists(atPath: path) else {
            return nil
        }
        return try? FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int
    }
}

private struct SSHConfigStoreError: Error {
    var message: String
    init(_ message: String) {
        self.message = message
    }
}

private struct SSHConfigHost: Encodable {
    var name: String
    var state: String
    var address: String?
    var user: String?
}

private struct SSHConfigProjection: Encodable {
    var path: String
    var config: String
    var written: Bool
    var printed: Bool
    var hosts: [SSHConfigHost]
    var installed: Bool
    var uninstalled: Bool
    var userConfig: String?
    var backup: String?
    var include: String?
}
