import ControlProtocol
import Foundation
import GitHubDomain
import SettingsDomain
import VirtualMachineDomain

/// `tartelet settings get|set`: reads and writes the Settings window's store, with the same ranges and locks.
@MainActor
struct SettingsCommands<Store: SettingsStore> {
    let store: Store
    let gitHub: GitHubCredentialsStore
    let ssh: [RunnerPool: VirtualMachineSSHCredentialsStore]
    let pools: VirtualMachinePools
    let isEditorStarted: @MainActor () -> Bool
    let beforeWrite: (@MainActor (Int) throws -> Void)?
    let app: ControlAppInfo

    func handle(_ invocation: ControlInvocation) -> Data {
        switch invocation.command.words {
        case ["settings", "get"]:
            return get(invocation.arguments.first)
        case ["settings", "set"]:
            return set(invocation.arguments, dryRun: invocation.switches.contains("--dry-run"))
        default:
            return usage("\(invocation.command.name) is not answered by this app")
        }
    }

    func templateRefusal(_ arguments: [String], machines: ManualMachines) async -> Data? {
        let before = snapshot()
        do {
            let pairs = try Self.pairs(arguments)
            let proposed = try proposal(pairs, from: before)
            let defaultHome = FileManager.default.homeDirectoryForCurrentUser.appending(component: ".tart")
            let library = proposed.tartHome == before.tartHome ? machines.selectedLibrary() : proposed.tartHome ?? defaultHome.path(percentEncoded: false)
            for pool in RunnerPool.allCases {
                let key = "\(pool.rawValue).template"
                let template = pool == .macOS ? proposed.macOSTemplate : proposed.linuxTemplate
                guard pairs.contains(where: { $0.0 == key }), let name = template.templateName,
                      before.values[key] != proposed.values[key] || before.tartHome != proposed.tartHome else {
                    continue
                }
                let system = await machines.templateOS(of: ManualMachineID(library: library, name: name))
                if system != pool.guestOS {
                    let reason = RunnerPool.allCases.first { $0.guestOS == system }.map { "\(name) runs \($0.title)" }
                        ?? "Tart could not read the OS of \(name)"
                    return failure(.refused(key, "\(reason). \(key) needs a \(pool.title) VM. Run `tartelet images list` to see each VM’s OS."))
                }
            }
            guard before == snapshot() else {
                return failure(.refused("template", "Settings changed while checking the template. Run the command again."))
            }
            return nil
        } catch let error as SettingsCommandError {
            return failure(error)
        } catch {
            return ControlJSON.failure(.internalError, code: "internal", message: error.localizedDescription, app: app)
        }
    }

    private func proposal(_ pairs: [(String, String)], from before: SettingsSnapshot) throws -> SettingsSnapshot {
        var proposed = before
        for (key, raw) in pairs {
            try proposed.apply(key, raw, maxima: maxima)
        }
        try proposed.validateLocks(changedFrom: before, pools: pools, editorStarted: isEditorStarted())
        try proposed.validateConflicts(changed: Set(pairs.map(\.0)))
        return proposed
    }

    private func get(_ key: String?) -> Data {
        let current = snapshot()
        if let key {
            guard let value = current.values[key] else {
                return failure(.usage, code: "notFound", message: "\(key) is not a setting. `tartelet settings get` lists every key.")
            }
            return reply(SettingsGetProjection(settings: [key: value]))
        }
        return reply(SettingsGetProjection(settings: current.values))
    }

    private func set(_ arguments: [String], dryRun: Bool) -> Data {
        let before = snapshot()
        let pairs: [(String, String)]
        let proposed: SettingsSnapshot
        do {
            pairs = try Self.pairs(arguments)
            proposed = try proposal(pairs, from: before)
        } catch let error as SettingsCommandError {
            return failure(error)
        } catch {
            return ControlJSON.failure(.internalError, code: "internal", message: error.localizedDescription, app: app)
        }

        let diff = before.diff(to: proposed, keys: pairs.map(\.0))
        let saved = Dictionary(uniqueKeysWithValues: pairs.map { ($0.0, proposed.values[$0.0] ?? .null) })
        if dryRun || diff.isEmpty {
            return reply(SettingsSetProjection(dryRun: dryRun, changed: !diff.isEmpty, diff: diff, settings: saved))
        }

        do {
            try write(proposed, keys: diff.map(\.key))
        } catch let error as SettingsCommandError {
            before.restore(store: store, gitHub: gitHub)
            return failure(error)
        } catch {
            before.restore(store: store, gitHub: gitHub)
            return ControlJSON.failure(
                .internalError, code: "writeFailed",
                message: "The settings write did not finish; the previous settings were restored.",
                app: app
            )
        }
        let after = snapshot()
        let written = Dictionary(uniqueKeysWithValues: pairs.map { ($0.0, after.values[$0.0] ?? .null) })
        return reply(SettingsSetProjection(dryRun: false, changed: true, diff: diff, settings: written))
    }

    private func write(_ proposed: SettingsSnapshot, keys: [String]) throws {
        for (index, key) in keys.enumerated() {
            try beforeWrite?(index)
            proposed.write(key, to: store, gitHub: gitHub)
        }
        let after = snapshot()
        for key in keys where after.values[key] != proposed.values[key] {
            throw SettingsCommandError.writeFailed
        }
    }

    private var maxima: [RunnerPool: Int] {
        Dictionary(uniqueKeysWithValues: RunnerPool.allCases.map { ($0, pools.fleet($0).maximumNumberOfMachines) })
    }

    private func snapshot() -> SettingsSnapshot {
        SettingsSnapshot(store: store, gitHub: gitHub, ssh: ssh)
    }

    private static func pairs(_ arguments: [String]) throws -> [(String, String)] {
        var seen: Set<String> = []
        var pairs: [(String, String)] = []
        var index = 0
        while index < arguments.count {
            let key = arguments[index]
            let value = arguments[index + 1]
            if seen.contains(key) {
                throw SettingsCommandError.invalidValue(key, "\(key) is given more than once")
            }
            seen.insert(key)
            pairs.append((key, value))
            index += 2
        }
        return pairs
    }

    private func reply(_ result: some Encodable) -> Data {
        ControlJSON.line(ControlReply(app: app, result: result))
    }

    private func usage(_ message: String) -> Data {
        ControlJSON.failure(.usage, code: "usage", message: message, app: app)
    }

    private func failure(_ exit: ControlExit, code: String, message: String) -> Data {
        ControlJSON.failure(exit, code: code, message: message, app: app)
    }

    private func failure(_ error: SettingsCommandError) -> Data {
        ControlJSON.failure(error.exit, code: error.code, message: error.message, app: app)
    }
}

enum SettingsJSON: Equatable, Encodable {
    case string(String)
    case integer(Int)
    case bool(Bool)
    case null

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case let .string(value):
            try container.encode(value)
        case let .integer(value):
            try container.encode(value)
        case let .bool(value):
            try container.encode(value)
        case .null:
            try container.encodeNil()
        }
    }
}

struct SettingsGetProjection: Encodable {
    var settings: [String: SettingsJSON]
}

struct SettingsDiffEntry: Encodable, Equatable {
    var key: String
    var old: SettingsJSON
    var new: SettingsJSON
}

struct SettingsSetProjection: Encodable {
    var dryRun: Bool
    var changed: Bool
    var diff: [SettingsDiffEntry]
    var settings: [String: SettingsJSON]
}

enum SettingsCommandError: Error {
    case notFound(String)
    case invalidValue(String, String)
    case conflict(String, String)
    case refused(String, String)
    case writeFailed

    var code: String {
        switch self {
        case .notFound:
            "notFound"
        case .invalidValue:
            "invalidValue"
        case .conflict:
            "conflict"
        case .refused:
            "refused"
        case .writeFailed:
            "writeFailed"
        }
    }

    var exit: ControlExit {
        switch self {
        case .notFound, .invalidValue:
            .usage
        case .conflict, .refused:
            .refused
        case .writeFailed:
            .internalError
        }
    }

    var message: String {
        switch self {
        case let .notFound(key):
            "\(key) is not a setting. `tartelet settings get` lists every key."
        case let .invalidValue(_, reason), let .conflict(_, reason), let .refused(_, reason):
            reason
        case .writeFailed:
            "The settings write did not finish; the previous settings were restored."
        }
    }
}
